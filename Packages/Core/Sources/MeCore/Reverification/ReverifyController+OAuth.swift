import CouliNetwork
import Foundation
import WalletCore

extension ReverifyController {
    public func authorize(_ provider: Reverification.Provider) {
        guard current, !busy, !gate.active, case let .authorize(providers) = step,
              providers.contains(provider), authorization?.available(provider) == true else { return }
        let fields = ["purpose": "reverify", "provider": provider.rawValue]
        guard let call = Reverification.post(Reverification.startAttempt, values: fields) else { return }
        begin()
        send(call) { controller, result in
            controller.created(result, provider)
        }
    }

    private func created(_ result: ApiResult, _ provider: Reverification.Provider) {
        guard case let .success(data?, _, _) = result,
              let attempt = try? JSONDecoder().decode(ReverifyAttempt.self, from: data),
              !attempt.id.isEmpty, !attempt.nonce.isEmpty, let authorization, authorization.available(provider)
        else { fail(result); return }
        waitingForAuthorization = true
        let ticket = turn
        task = Task { @MainActor [weak self] in
            guard !Task.isCancelled, self?.turn == ticket, self?.current == true else {
                self?.aborted(ticket)
                return
            }
            let result = await authorization.authorize(provider, nonce: attempt.nonce)
            guard !Task.isCancelled, let self, turn == ticket, waitingForAuthorization else { return }
            // 系统授权回调有可能早于应用回前台。保留原超时，离页/换号/超时都唤醒等待并作废本次操作。
            if !foreground {
                await withCheckedContinuation { activation = $0 }
            }
            guard !Task.isCancelled, turn == ticket, waitingForAuthorization else { return }
            task = nil
            timeout?.cancel()
            timeout = nil
            waitingForAuthorization = false
            guard current, !gate.active else { pause(); return }
            finish(result, attempt: attempt.id, provider: provider)
        }
        timeout = Task { @MainActor [weak self, timeoutMillis] in
            do { try await Task.sleep(for: .milliseconds(timeoutMillis)) } catch { return }
            self?.aborted(ticket)
        }
    }

    private func finish(
        _ result: Reverification.Authorization, attempt: String, provider: Reverification.Provider
    ) {
        guard var values = result.fields(for: provider) else {
            busy = false
            if case .cancelled = result {
                return
            }
            message = TextLine("error.20004")
            return
        }
        values["provider"] = provider.rawValue
        values["attempt_id"] = attempt
        check(Reverification.post(Reverification.providerCheck, values: values))
    }

    func stopAuthorization() {
        task?.cancel()
        resumeActivation()
        task = nil
        timeout?.cancel()
        timeout = nil
        if waitingForAuthorization {
            waitingForAuthorization = false
            authorization?.cancel()
        }
    }

    private func aborted(_ ticket: UUID) {
        guard turn == ticket, waitingForAuthorization else { return }
        turn = UUID()
        stopAuthorization()
        busy = false
        message = TextLine("error.20004")
    }
}

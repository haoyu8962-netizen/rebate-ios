import Combine
import CouliNetwork
import Foundation
import Privacy

/// BR-ID-11。一个会话的并发 10004 共用一次阅读、决定和上报。业务动作留在各自的调用栈中，
/// 不把请求体、凭据或续体写入磁盘。退出账号、环境切换和撤回都不能把等待传给新用户。
@MainActor
final class PrivacyRenewal: ObservableObject {
    enum Phase: Equatable {
        case idle, loading, unavailable, reading(String), first, second, submitting, unconfirmed
    }

    @Published private(set) var phase: Phase = .idle
    private weak var privacy: PrivacyController?
    private weak var network: AppNetwork?
    private var owner: RequestOwnership?
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var work: Task<Void, Never>?
    private var lifetime: Task<Void, Never>?
    private var sequence: UInt64 = 0
    private var explained = false
    private var loaded = false

    var waiting: Int {
        waiters.count
    }

    var active: Bool {
        phase != .idle
    }

    var article: BundledAgreement? {
        guard case let .reading(type) = phase else { return nil }
        return privacy?.agreements?.document(type: type)
    }

    func resolve(_ request: RequestOwnership, network: AppNetwork, privacy: PrivacyController) async -> Bool {
        guard !Task.isCancelled, privacy.agreements?.available == true, request.account != nil,
              privacy.state.decision == .consented, !privacy.state.mustPrompt,
              network.source.credentialsReadableNow, network.ownershipNow() == request else { return false }
        if let owner, owner != request {
            finish(false)
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                waiters[id] = continuation
                if self.owner == nil {
                    self.network = network
                    self.privacy = privacy
                    self.owner = request
                    monitorSession()
                    load()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
    }

    private var ownsSession: Bool {
        guard let owner, let network, let privacy, network.source.privacy === privacy,
              privacy.state.decision == .consented, privacy.agreements?.available == true,
              network.source.credentialsReadableNow else { return false }
        return network.client.invalidationTicket == owner.epoch && network.client.sessionGeneration == owner.generation
    }

    private func monitorSession() {
        lifetime = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                if !ownsSession {
                    finish(false)
                    return
                }
            }
        }
    }

    private func load() {
        guard ownsSession, let library = privacy?.agreements else { return finish(false) }
        phase = .loading
        loaded = false
        library.unpin(.renewal)
        let ticket = sequence
        work = Task { @MainActor [weak self] in
            let ready = await library.prepareRenewal()
            guard let self, !Task.isCancelled, sequence == ticket else { return }
            guard ownsSession else { return finish(false) }
            loaded = ready
            phase = ready ? .reading("privacy") : .unavailable
        }
    }

    func retry() {
        guard phase == .unavailable || phase == .unconfirmed else { return }
        load()
    }

    func open(_ link: AgreementLink) {
        guard phase == .first || phase == .second else { return }
        guard loaded, privacy?.agreements?.document(type: link.agreementType) != nil else { return load() }
        phase = .reading(link.agreementType)
    }

    func finishedReading() {
        guard case .reading = phase else { return }
        phase = explained ? .second : .first
    }

    func disagree() {
        guard phase == .first || phase == .unavailable || phase == .unconfirmed else { return }
        explained = true
        phase = .second
    }

    func stillDisagree() {
        guard phase == .second else { return }
        if ownsSession {
            privacy?.declineRenewal()
        }
        finish(false)
    }

    func agree() {
        guard phase == .first || phase == .second else { return }
        guard loaded else { return load() }
        guard ownsSession, let network, let owner, network.ownershipNow() == owner, let privacy,
              let versions = privacy.agreements?.versions else { return finish(false) }
        let record = privacy.renewalRecord(version: versions.privacy)
        let displayed = ConsentVersions(privacy: versions.privacy, agreement: versions.agreement)
        let ticket = sequence
        phase = .submitting
        work = Task { @MainActor [weak self, weak network] in
            guard let network, !Task.isCancelled else { return }
            var call = record.call
            call.requiresSession = true
            let result = await network.client.send(call, isValid: { true }, sendAllowed: { true }, expected: owner)
            guard let self, !Task.isCancelled, sequence == ticket else { return }
            guard ownsSession, network.ownershipNow() == owner else { return finish(false) }
            guard case .success = result else {
                // 非幂等写入不在后台盲重试。只能由本人再次查看并显式决定。
                phase = .unconfirmed
                return
            }
            finish(privacy.acceptRenewal(record: record, versions: displayed))
        }
    }

    func invalidate() {
        finish(false)
    }

    private func cancel(_ id: UUID) {
        guard let item = waiters.removeValue(forKey: id) else { return }
        item.resume(returning: false)
        if waiters.isEmpty, phase != .submitting {
            finish(false)
        }
    }

    private func finish(_ granted: Bool) {
        sequence &+= 1
        lifetime?.cancel()
        lifetime = nil
        work?.cancel()
        work = nil
        owner = nil
        privacy?.agreements?.unpin(.renewal)
        privacy = nil
        network = nil
        loaded = false
        explained = false
        let pending = waiters
        waiters = [:]
        phase = .idle
        for waiter in pending.values {
            waiter.resume(returning: granted)
        }
    }
}

import BridgeHost
import Foundation

/// 规划/04 §9。只有 BridgeHost 已通过登录、来源与手势检查的当前页面可以调用。
/// 网页手动粘贴不进入商品解析，不写任何提示或去重记录。
@MainActor
final class ClipboardBridgeRead {
    let page: UUID
    let screen: Int64
    let session: UInt64
    let network: UInt64
    var progress: Progress?
    var timeout: Task<Void, Never>?
    var reply: CheckedContinuation<BridgeOutcome, Never>?

    init(page: UUID, app: AppClipboard) {
        self.page = page
        screen = app.screenGen
        session = app.deps.sessionGeneration()
        network = app.deps.networkEpoch()
    }
}

extension AppClipboard {
    func bridgePaste(page: UUID, deadline: Duration = .milliseconds(4500)) async -> BridgeOutcome {
        guard !Task.isCancelled, automatic.active, watcher.inForeground, path.last?.id == page,
              deps.privacy() == .consented, overlayClear() else { return .fail(BridgeCode.cancelled) }
        guard let reader = automatic.reader, automatic.bridge == nil else { return .fail(BridgeCode.nativeError) }
        let ticket = ClipboardBridgeRead(page: page, app: self)
        automatic.bridge = ticket
        let answer: BridgeOutcome = await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                ticket.reply = reply
                guard !Task.isCancelled else {
                    endBridgePaste(ticket, result: .fail(BridgeCode.cancelled))
                    return
                }
                // 必须先于桥的 5 秒超时交付明确的不可用结果。
                ticket.timeout = Task { @MainActor [weak self, weak ticket] in
                    do { try await Task.sleep(for: deadline) } catch { return }
                    guard let ticket else { return }
                    self?.endBridgePaste(ticket, result: .fail(BridgeCode.nativeError))
                }
                let progress = reader.readText { [weak self, weak ticket] value in
                    guard let self, let ticket, automatic.bridge === ticket else { return }
                    endBridgePaste(ticket, result: bridgePasteResult(value))
                }
                if automatic.bridge === ticket {
                    ticket.progress = progress
                }
            }
        } onCancel: {
            Task { @MainActor [weak self, weak ticket] in
                guard let ticket else { return }
                self?.endBridgePaste(ticket, result: .fail(BridgeCode.cancelled))
            }
        }
        // 回调与等待方恢复可以相隔一次页面切换，必须在交付时核对。
        guard !Task.isCancelled, watcher.inForeground, ticket.screen == screenGen, path.last?.id == ticket.page,
              ticket.session == deps.sessionGeneration(), ticket.network == deps.networkEpoch(),
              deps.privacy() == .consented, overlayClear() else { return .fail(BridgeCode.cancelled) }
        return answer
    }

    private func bridgePasteResult(_ value: ClipboardReadResult) -> BridgeOutcome {
        switch value {
        case let .text(text): .ok(["text": text])
        case .empty: .ok(["text": ""])
        case .denied: .fail(BridgeCode.cancelled)
        case .unavailable: .fail(BridgeCode.nativeError)
        }
    }

    func cancelBridgePaste() {
        guard let ticket = automatic.bridge else { return }
        endBridgePaste(ticket, result: .fail(BridgeCode.cancelled))
    }

    private func endBridgePaste(_ ticket: ClipboardBridgeRead, result: BridgeOutcome) {
        guard automatic.bridge === ticket else { return }
        automatic.bridge = nil
        let reply = ticket.reply
        ticket.reply = nil
        reply?.resume(returning: result)
        ticket.timeout?.cancel()
        ticket.progress?.cancel()
        ticket.timeout = nil
        ticket.progress = nil
    }
}

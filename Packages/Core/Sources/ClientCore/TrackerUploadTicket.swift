import Foundation

/// 一个上报批次的发送归属票据（APP-03b iOS R1-05，F-AND-12）：交给 sink 时签发，撤回同意、切换环境（队列清理世代
/// 变化）时作废，并调用登记的取消动作。发送方实际发送前核对 `isValid`，并以 `clientTicket` 作请求的作废世代。
public final class TrackerUploadTicket: @unchecked Sendable {
    /// 签发时队列的清理世代。
    public let generation: UInt64
    /// 签发时 ApiClient 的作废世代（撤回同意、切换环境时 +1）；没有接 ApiClient 时为 nil。
    public let clientTicket: UInt64?
    /// 这一批事件的账号（事件里的 user_id）；游客为 nil。发送方据此决定带谁的令牌。
    public let account: String?
    private let lock = NSLock()
    private var cancelled = false
    private var finished = false
    private var cancelHandlers: [@Sendable () -> Void] = []

    init(generation: UInt64, clientTicket: UInt64?, account: String? = nil) {
        self.generation = generation
        self.account = account
        self.clientTicket = clientTicket
    }

    /// 仍可发送（没被作废）。
    public var isValid: Bool {
        lock.withLock { !cancelled }
    }

    /// sink 登记它安排的发送任务的取消动作；票据已作废时立即调用。
    public func onCancel(_ handler: @escaping @Sendable () -> Void) {
        let runNow: Bool = lock.withLock {
            if cancelled {
                return true
            }
            cancelHandlers.append(handler)
            return false
        }
        if runNow {
            handler()
        }
    }

    /// sink 的发送已结束（成功或失败）：队列不再持有它。
    public func finish() {
        lock.withLock {
            finished = true
            cancelHandlers.removeAll()
        }
    }

    var isOutstanding: Bool {
        lock.withLock { !cancelled && !finished }
    }

    func cancel() {
        let handlers: [@Sendable () -> Void] = lock.withLock {
            cancelled = true
            let all = cancelHandlers
            cancelHandlers.removeAll()
            return all
        }
        handlers.forEach { $0() }
    }
}

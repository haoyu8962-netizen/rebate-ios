import Foundation
import Generated

public enum CashierStage: Equatable, Sendable {
    case selecting
    case creating
    case waitingForSDK
    case checking
    case confirming
    case retryable
    case busy
    case switching
    case switchPending
    case cancelling
    case cancelPending
    case paid
    case closed
    case disabled
    case stale

    public var settled: Bool {
        self == .paid || self == .closed
    }

    public var allowsRefresh: Bool {
        self == .confirming || self == .switchPending || self == .cancelPending || self == .retryable
    }

    public var allowsCreate: Bool {
        self == .selecting || self == .retryable || self == .busy
    }
}

public struct CashierState: Sendable, Equatable {
    public internal(set) var stage: CashierStage = .selecting
    public internal(set) var selection: PayChannel
    public internal(set) var order: CashierOrder?
    public internal(set) var channels: [PayChannel]
    public internal(set) var requestedSwitch: PayChannel?
    public internal(set) var closedAfterCancellation = false
    public internal(set) var lookupFailed = false

    public var canCancel: Bool {
        order?.status == .pending && (stage == .retryable || stage == .confirming)
    }
}

enum CashierPending {
    /// 已付或可能已付，结束前不放行第二次付款。
    case confirm
    /// SDK 明确取消或没能调起，且服务端仍为待支付。
    case retry
    case switchChannel
    case cancel
}

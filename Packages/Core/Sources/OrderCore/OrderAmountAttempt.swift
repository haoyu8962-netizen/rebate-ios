import CouliNetwork
import Foundation

/// 同一笔局部重试独占一个身份恢复槽。恢复时重新验证页面并重新发出单笔请求，不消费身份未知时的旧结果。
@MainActor
struct OrderAmountAttempt<Source: OrderAmountSource> {
    let ticket: OrderAmountTicket
    let key: UUID
    let visible: (Source) -> Bool
    let settle: (Source, ApiResult) -> Void

    var id: String {
        ticket.row.orderId
    }
}

@MainActor
protocol OrderAmountSource: AnyObject {
    var api: OrderApi { get }
    var owner: OrderOwner { get }
    var ownerCheck: IdentityCheck { get }
    var gate: OrderRateGate { get }
    var requests: OrderInFlight { get }
    var env: OrderListEnv? { get }
    var deferral: IdentityDeferral { get }
    var amountReads: OrderAmountReads { get set }
}

extension OrderListController: OrderAmountSource {
    var amountReads: OrderAmountReads {
        get { snapshot.amountReads }
        set { snapshot.amountReads = newValue }
    }
}

extension OrderDetailController: OrderAmountSource {
    var amountReads: OrderAmountReads {
        get { snapshot.amountReads }
        set { snapshot.amountReads = newValue }
    }
}

extension OrderAmountSource {
    func startAmount(
        _ ticket: OrderAmountTicket, visible: @escaping (Self) -> Bool,
        settle: @escaping (Self, ApiResult) -> Void
    ) {
        guard !gate.active, visible(self) else { return }
        let key = amountReads.begin(ticket.row.orderId)
        sendAmount(OrderAmountAttempt(ticket: ticket, key: key, visible: visible, settle: settle), recheck: true)
    }

    private func sendAmount(_ attempt: OrderAmountAttempt<Self>, recheck: Bool) {
        guard confirm(attempt, recheck: recheck) else { return }
        guard !gate.active, attempt.visible(self) else {
            amountReads.finish(attempt.id, attempt.key)
            return
        }
        requests.send(api, OrderAmountRead.call(attempt.id), gate: gate, owner: owner) { [weak self] result in
            guard let self, confirm(attempt, recheck: false, limit: OrderErrorAction.disableMillis(result)) else {
                return
            }
            guard amountReads.finish(attempt.id, attempt.key), attempt.visible(self) else { return }
            attempt.settle(self, result)
        }
    }

    private func confirm(_ attempt: OrderAmountAttempt<Self>, recheck: Bool, limit: Int64 = 0) -> Bool {
        guard amountReads.attempts[attempt.id] == attempt.key, amountReads.busy.contains(attempt.id) else {
            return false
        }
        let check = owner == attempt.ticket.owner ? ownerCheck : .stale
        // 凭据暂不可读时也要从原响应时刻计算本会话的禁用期，防止其他入口在恢复时抢发请求。
        // 未确认的业务结果仍然丢弃。换代由共享闸门统一清空，已作废请求不能给新会话设限。
        if check != .stale, limit > 0 {
            gate.start(limit)
        }
        switch check {
        case .current:
            return true
        case .stale:
            amountReads.finish(attempt.id, attempt.key)
        case .unknown:
            deferral.hold(OrderAmountReads.slot(attempt.key)) { [weak self] in
                self?.sendAmount(attempt, recheck: false)
            }
            if recheck {
                env?.recheckIdentity()
            }
        }
        return false
    }
}

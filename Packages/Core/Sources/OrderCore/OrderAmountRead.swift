import CouliNetwork
import Foundation

/// 金额补取票据在渲染时固定页面、身份、查询和订单。同一页重试同一张卡，旧按钮也不能再次生效。
public struct OrderAmountTicket: Equatable {
    let page: ObjectIdentifier
    let owner: OrderOwner
    let round: Int
    let generation: Int
    let row: OrderSummary
    let previous: UUID?
}

struct OrderAmountReads: Equatable {
    private(set) var generation = 0
    var attempts: [String: UUID] = [:]
    var busy: Set<String> = []

    mutating func begin(_ id: String) -> UUID {
        let key = UUID()
        attempts[id] = key
        busy.insert(id)
        return key
    }

    static func slot(_ key: UUID) -> String {
        "amount." + key.uuidString
    }

    @MainActor
    mutating func reset(_ deferral: IdentityDeferral) {
        for id in busy {
            if let key = attempts[id] {
                deferral.drop(Self.slot(key))
            }
        }
        attempts = [:]
        busy = []
        generation += 1
    }

    @discardableResult
    mutating func finish(_ id: String, _ key: UUID) -> Bool {
        guard attempts[id] == key else { return false }
        return busy.remove(id) != nil
    }
}

enum OrderAmountRead {
    @MainActor
    static func call(_ orderId: String) -> ApiCall {
        ApiCall(operationId: OrderDetailController.operation, pathParams: ["order_id": orderId])
    }

    /// 局部补取不用旧缓存。整单解析成功后仍要按来源页校验投影，不能把别单的成功外壳视为本单成功。
    static func response(_ result: ApiResult) -> OrderSummary? {
        guard case let .success(data, _, _) = result,
              let object = JSONPick.parse(data) as? [String: Any],
              JSONPick.fenValid(object, "actual_fen"), JSONPick.fenValid(object, "clawback_fen"),
              let summary = OrderJSON.detail(object)?.summary else { return nil }
        if summary.isOtherProduct {
            let forbidden = ["title", "image_url", "product_key"]
            guard summary.isShare, forbidden.allSatisfy({ object[$0] == nil || object[$0] is NSNull }) else {
                return nil
            }
        }
        let values = [summary.payAmountFen, summary.estRebateFen, summary.actualFen, summary.clawbackFen]
        guard values.compactMap(\.self).allSatisfy({ $0 >= 0 }) else { return nil }
        return summary
    }

    @MainActor
    static func error(_ result: ApiResult, gate: OrderRateGate) -> OrderErrorView? {
        switch result {
        case let .success(_, trace, _):
            OrderErrorView(actionRaw: OrderErrorKind.errorTrace6, textKey: "state.load_failed.title",
                           showTrace6: true, traceId: trace)
        case let .localReject(reason) where reason == LocalRejectReason.callCancelled:
            nil
        case let .localReject(reason) where reason == LocalRejectReason.sendBlocked:
            OrderErrorView(actionRaw: OrderErrorKind.retryAfter, textKey: "error.42901",
                           disableMs: gate.remainingMillis)
        default:
            OrderErrorAction.view(
                target: OrderErrorAction.detail, result: result, hasCache: false, filtered: false
            )
        }
    }
}

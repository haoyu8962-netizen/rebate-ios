import CouliNetwork
import Generated

extension CashierController {
    func lookup() {
        guard let id = lookupID else {
            state.stage = .stale
            return
        }
        guard active, !gate.active else {
            state.stage = pendingStage(canRetry: false)
            return
        }
        state.lookupFailed = false
        state.stage = .checking
        send(orderCall("getPayOrder", id)) { controller, result in
            controller.applyStatus(result, id: id)
        }
    }

    func applyStatus(_ result: ApiResult, id: String) {
        switch result {
        case let .success(data, _, _):
            guard let object = CashierOrder.object(data), object["launch"] == nil,
                  let order = CashierOrder(object, quote: quote, matching: id),
                  state.order.map({ $0.channel == order.channel && $0.expires == order.expires }) ?? true else {
                state.stage = .stale
                return
            }
            receive(order)
        case .failure(30701, _, _, _, _, _), .failure(10405, _, _, _, _, _), .sessionCleared:
            close()
        default:
            state.lookupFailed = true
            state.stage = pendingStage(canRetry: false)
        }
    }

    private func receive(_ order: CashierOrder) {
        state.order = order
        state.selection = order.channel
        state.lookupFailed = false
        switch order.status {
        case .pending:
            let valid = active && offered(order.channel) && min(quote.expires, order.expires) > host.now
            state.stage = pendingStage(canRetry: valid)
        case .paid:
            state.stage = .paid
        case .closed:
            state.closedAfterCancellation = pending == .cancel
            state.stage = .closed
        case .unknown:
            state.stage = .stale
        }
    }

    private func pendingStage(canRetry: Bool) -> CashierStage {
        switch pending {
        case .cancel: .cancelPending
        case .switchChannel: .switchPending
        case .retry: canRetry ? .retryable : .confirming
        case .confirm: .confirming
        }
    }
}

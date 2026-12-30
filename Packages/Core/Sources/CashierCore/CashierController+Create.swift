import CouliNetwork
import Foundation
import Generated

extension CashierController {
    func create(channel: PayChannel, switching: Bool) {
        guard offered(channel), quote.expires > host.now,
              state.order.map({ $0.expires > host.now }) ?? true else {
            state.stage = lookupID == nil ? .stale : .confirming
            return
        }
        // 网络无结论时同一渠道沿用原键，切换渠道或已明确终结时换键。调用始终由用户触发。
        if attempting?.channel != channel {
            attempting = (channel, UUID().uuidString.lowercased())
        }
        guard let key = attempting?.key, let call = quote.orderCall(channel, key: key) else {
            state.stage = .disabled
            return
        }
        state.lookupFailed = false
        interrupted = false
        state.stage = .creating
        send(call) { controller, result in
            controller.created(result, channel: channel, switching: switching)
        }
    }

    private func created(_ result: ApiResult, channel: PayChannel, switching: Bool) {
        switch result {
        case let .success(data, _, _):
            attempting = nil
            guard let object = CashierOrder.object(data),
                  let order = CashierOrder(object, quote: quote),
                  order.channel == channel, order.status == .pending,
                  accepts(order, switching: switching) else {
                state.stage = .stale
                return
            }
            state.order = order
            state.selection = channel
            lookupID = order.id
            pending = .confirm
            guard !interrupted, active, offered(channel),
                  min(quote.expires, order.expires) > host.now,
                  let input = CashierLaunch(channel: channel, object: object["launch"]) else {
                state.stage = .confirming
                return
            }
            launch(input)
        case let .failure(code, _, data, _, _, _):
            creationFailed(code, data: data, channel: channel, switching: switching)
        case .sessionCleared:
            close()
        default:
            state.stage = .busy
        }
    }

    private func accepts(_ order: CashierOrder, switching: Bool) -> Bool {
        guard let old = state.order else { return true }
        if switching {
            return old.channel != order.channel && old.id != order.id
        }
        return old.id == order.id && old.channel == order.channel && old.expires == order.expires
    }

    private func creationFailed(_ code: Int, data: Data?, channel: PayChannel, switching: Bool) {
        switch code {
        case 30902:
            attempting = nil
            guard let id = CashierOrder.object(data)?["pay_order_id"] as? String, CashierOrder.validID(id) else {
                state.stage = .stale
                return
            }
            state.order = nil
            lookupID = id
            pending = .confirm
            lookup()
        case 20902:
            attempting = nil
            // 服务端还在确认原单，此时只能查原单，不能再次付款。
            pending = switching ? .switchChannel : .confirm
            state.stage = lookupID == nil ? .stale : (switching ? .switchPending : .confirming)
        case 50306, 20901:
            attempting = nil
            if switching, code == 50306 {
                // 商户已开始处理新渠道，不能继续把旧单当作当前支付单。
                state.order = nil
                lookupID = nil
                state.selection = channel
            }
            state.stage = .busy
        case 30901, 10405, 30701, 20001:
            attempting = nil
            state.stage = .disabled
        default:
            state.stage = .busy
        }
    }

    private func launch(_ input: CashierLaunch) {
        let round = UUID()
        awaiting = round
        state.stage = .waitingForSDK
        let started = sdk.start(input) { [weak self] result in
            self?.returned(result, round: round)
        }
        guard !started, awaiting == round, current else { return }
        awaiting = nil
        // 既没有离开应用也没有从渠道返回，不调 returned。仍要先查原单才可重试。
        pending = .retry
        lookup()
    }

    private func returned(_ outcome: CashierReturn, round: UUID) {
        guard current, awaiting == round, state.stage == .waitingForSDK else { return }
        awaiting = nil
        guard active else {
            deferredReturn = outcome
            return
        }
        processReturn(outcome)
    }

    /// 官方 SDK 没有给出回调时，用户可点击「查询结果」确认已回到本页。迟到或重复的回调不再处理。
    public func checkAfterReturn() {
        guard current, active, let round = awaiting else { return }
        returned(.needsConfirmation, round: round)
    }

    func processReturn(_ outcome: CashierReturn) {
        guard let id = lookupID else { return }
        pending = outcome == .needsConfirmation ? .confirm : .retry
        state.stage = .checking
        // 无请求体、无 SDK 结果、不重试 returned。写响应本身永远不能证明付款成功。
        send(orderCall("payOrderReturned", id)) { controller, _ in controller.lookup() }
    }
}

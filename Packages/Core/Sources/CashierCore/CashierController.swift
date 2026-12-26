import Combine
import CouliNetwork
import Foundation
import Generated

/// APP-15。只允许原生页显式确认调起。选择、回前台、刷新、SDK 回调和状态轮转均不自动付款。
@MainActor
public final class CashierController: ObservableObject {
    @Published public internal(set) var state: CashierState
    public let quote: CashierQuote
    public let gate: RetryAfterGate

    let host: CashierHost
    let api: CashierAPI
    let sdk: CashierSDK
    let owner: RequestOwnership
    var active = true
    var interrupted = false
    var ended = false
    var awaiting: UUID?
    var deferredReturn: CashierReturn?
    var request: Task<Void, Never>?
    var attempting: (channel: PayChannel, key: String)?
    var lookupID: String?
    var pending: CashierPending = .confirm
    var beforeSwitch: CashierStage = .selecting

    public init?(quote: CashierQuote, host: CashierHost, api: CashierAPI, sdk: CashierSDK,
                 gate: RetryAfterGate = RetryAfterGate()) {
        guard let owner = host.owner, owner.pinsAccount, owner.account?.isEmpty == false,
              quote.expires > host.now else { return nil }
        let channels = host.availability.offeredChannels(for: quote, sdk: sdk)
        guard let first = channels.first else { return nil }
        self.quote = quote
        self.host = host
        self.api = api
        self.sdk = sdk
        self.owner = owner
        self.gate = gate
        state = CashierState(selection: first, channels: channels)
    }

    public func choose(_ channel: PayChannel) {
        guard canInteract, state.stage.allowsCreate, state.selection != channel,
              offered(channel), state.channels.contains(channel) else { return }
        if state.order != nil || state.stage == .busy {
            beforeSwitch = state.stage
            state.requestedSwitch = channel
            state.stage = .switching
        } else {
            state.selection = channel
        }
    }

    public func keepChannel() {
        guard current, state.stage == .switching else { return }
        state.requestedSwitch = nil
        state.stage = beforeSwitch
    }

    public func confirmSwitch() {
        guard canInteract, state.stage == .switching, let channel = state.requestedSwitch else { return }
        state.requestedSwitch = nil
        create(channel: channel, switching: true)
    }

    public func confirm() {
        guard canInteract, state.stage.allowsCreate else { return }
        create(channel: state.selection, switching: false)
    }

    public func refresh() {
        guard canInteract, state.stage.allowsRefresh else { return }
        lookup()
    }

    public func cancelOrder() {
        guard canInteract, state.canCancel, let id = state.order?.id else { return }
        pending = .cancel
        state.stage = .cancelling
        send(orderCall("cancelPayOrder", id)) { controller, result in
            controller.applyStatus(result, id: id)
        }
    }

    public func copyID() {
        guard current, active, let order = state.order else { return }
        host.copyPaymentID(order.id)
    }

    public func contactSupport() {
        guard current, active else { return }
        host.contactSupport()
    }

    public func foreground(_ isActive: Bool) {
        guard current else { return }
        active = isActive
        if !isActive {
            if state.stage == .creating {
                interrupted = true
            }
            return
        }
        if let deferredReturn {
            self.deferredReturn = nil
            processReturn(deferredReturn)
        } else if state.stage == .confirming, request == nil, !gate.active {
            lookup()
        } else if state.stage.allowsCreate {
            syncAvailability()
        }
    }

    /// 跳出支付页、切换账号、隐私撤回等由原生宿主调用。收尾不发关单请求。
    public func close() {
        ended = true
        request?.cancel()
        request = nil
        deferredReturn = nil
        awaiting = nil
        attempting = nil
        lookupID = nil
        state = CashierState(stage: .disabled, selection: .unknown, channels: [])
    }

    /// 经宿主主动通知身份及开关变化。服务关闭后已有订单仍能查状态，不会再调起。
    public func syncAvailability() {
        guard current, !state.stage.settled else { return }
        state.channels = host.availability.offeredChannels(for: quote, sdk: sdk)
        if state.stage.allowsCreate || state.stage == .switching {
            if quote.expires <= host.now || !state.channels.contains(state.selection) {
                state.requestedSwitch = nil
                state.stage = state.order == nil ? .stale : .confirming
            }
        }
    }

    var current: Bool {
        guard !ended else { return false }
        guard host.owner == owner else {
            close()
            return false
        }
        return true
    }

    var canInteract: Bool {
        current && active && !gate.active && request == nil && awaiting == nil && deferredReturn == nil
    }

    func offered(_ channel: PayChannel) -> Bool {
        host.availability.offeredChannels(for: quote, sdk: sdk).contains(channel)
    }

    func orderCall(_ operation: String, _ id: String) -> ApiCall {
        ApiCall(operationId: operation, pathParams: ["pay_order_id": id], requiresSession: true)
    }

    func send(_ call: ApiCall, receive: @escaping @MainActor (CashierController, ApiResult) -> Void) {
        let probe = gate.probe()
        request = Task { @MainActor [weak self, api, owner] in
            guard !Task.isCancelled, self?.current == true else { return }
            let result = await api.send(
                call, isValid: { !Task.isCancelled }, sendAllowed: probe.allowed, expected: owner
            )
            guard !Task.isCancelled, let self, current else { return }
            request = nil
            if case let .failure(42901, _, _, _, effect, _) = result {
                gate.start(effect.disableMillis ?? 5000)
            }
            receive(self, result)
        }
    }
}

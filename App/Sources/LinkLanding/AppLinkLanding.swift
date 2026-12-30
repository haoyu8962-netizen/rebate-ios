import CouliNetwork
import DesignSystem
import Foundation
import MeCore
import ProductSearch
import Router
import SwiftUI
import Trade

/// 页面只在进栈时建一份购买执行器。登录覆盖时不销毁，真正出栈后取消查询和待办。
@MainActor
final class AppLinkLanding: ObservableObject {
    enum State {
        case loading
        case failed
        case invalid(LinkLanding.InvalidReason)
        case ready(LinkLanding)
    }

    @Published private(set) var state = State.loading
    @Published private(set) var status: PlatformPurchase = .maintenance
    @Published private(set) var stopped: ProductStop.Reason?
    private(set) var owner: MeIdentity?
    private(set) var purchase: OpenPurchaseController?
    private(set) var pending: AnyView?
    let gate: RetryAfterGate
    private let me: AppMe
    private let destination: RouteDestination
    private let search: AppSearch
    private var task: Task<Void, Never>?
    private var stamp: UUID?
    private var left = false
    private var subscription: SearchObservation?
    private var changes: SearchObservation?

    init(destination: RouteDestination, search: AppSearch, me: AppMe) {
        self.me = me
        self.destination = destination
        self.search = search
        gate = search.trade?.linkReadGate ?? RetryAfterGate()
        guard let trade = search.trade, !destination.readonly else { return }
        let controller = trade.makePurchase(
            for: destination, updateCard: { [weak self] target, apply in self?.update(target, transform: apply) },
            refetchCard: { _, _, _ in }
        )
        purchase = controller
        controller.onLinkInvalid = { [weak self] reason in self?.invalidate(reason) }
        controller.onProductStop = { [weak self] item, code in self?.stop(item, code: code) }
        pending = search.orders?.pendingSlot(for: destination, purchase: controller, trade: trade)
        subscription = search.purchaseStatus.observePurchaseStatus { [weak self] in self?.refresh() }
        changes = search.products.observe { [weak self] _ in self?.refresh() }
        let id = destination.id
        search.lifetimes.register(destination) { [weak self, weak trade] in
            self?.leave()
            trade?.pageLeft(id)
        }
    }

    private func current(_ identity: MeIdentity) -> Bool {
        !left && !destination.readonly && me.router.path.last?.id == destination.id &&
            me.sceneActive && !me.routing.mustShowForceUpdate && me.isCurrent(identity) &&
            identity.level != MeLevel.basic && (!identity.member || me.sessionScope() == "full") &&
            me.availableRoutes().contains(LinkLanding.route)
    }

    func appear(retry: Bool = false) {
        let identity = me.currentIdentity
        guard current(identity), let expected = identity.request else { return }
        if identity != owner {
            reset()
            owner = identity
        }
        if !retry {
            guard case .loading = state else { refresh(); return }
        } else {
            guard case .failed = state else { return }
        }
        guard task == nil else { return }
        guard !gate.active else { state = .failed; return }
        guard let id = destination.params["link_id"]?.stringValue, var request = LinkLanding.read(id) else {
            state = .invalid(.notFound)
            return
        }
        request.requiresSession = identity.member
        send(request, identity: identity, expected: expected, id: id)
    }

    private func send(_ request: ApiCall, identity: MeIdentity, expected: RequestOwnership, id: String) {
        let client = me.client
        let token = UUID()
        stamp = token
        state = .loading
        task = Task { @MainActor [weak self, gate, request] in
            let result = await client.send(request, isValid: { !Task.isCancelled },
                                           sendAllowed: gate.sendAllowed, expected: expected)
            guard let self, !Task.isCancelled, stamp == token, !left else { return }
            task = nil
            if case let .failure(42901, _, _, _, effect, _) = result, me.isCurrent(identity) {
                gate.start(effect.disableMillis ?? 5000)
            }
            guard current(identity) else { return }
            receive(result, id: id, identity: identity)
        }
    }

    private func receive(_ result: ApiResult, id: String, identity: MeIdentity) {
        switch result {
        case let .success(data, _, _):
            guard let page = LinkLanding(data: data, requested: id, signedIn: identity.member) else {
                state = .failed
                return
            }
            state = .ready(page)
            refresh()
        case .failure(30144, _, _, _, _, _):
            invalidate(.notFound)
        default:
            state = .failed
        }
    }

    private func refresh() {
        guard !left, case let .ready(page) = state else { return }
        status = search.purchaseStatus.purchase(platform: page.platform)
        if let known = search.products.stop(page.card)?.reason ?? ProductStop.initialReason(page.card) {
            stopped = known
        }
    }

    func buy(_ linkID: String) {
        guard case let .ready(page) = state, linkID == page.linkID, let owner, current(owner),
              stopped == nil, ProductCardMapper.linkPrice(page.card) != nil,
              search.purchaseStatus.purchase(platform: page.platform).allowsBuy,
              purchase?.canTap == true else { return }
        purchase?.buy(page.card, spm: "LinkLanding.card.buy")
    }

    func openSearch() {
        guard let owner, current(owner) else { return }
        if case let .ready(page) = state, stopped != nil {
            purchase?.similar(page.card)
        } else if case .invalid = state {
            me.open("Search", params: [:], from: destination.id)
        }
    }

    private func update(_ target: TradeObject, transform: (TradeObject) -> TradeObject) {
        guard !left, let owner, me.isCurrent(owner), case let .ready(page) = state,
              let next = page.updating(target, transform: transform) else { return }
        state = .ready(next)
        refresh()
    }

    private func invalidate(_ reason: LinkLanding.InvalidReason) {
        guard !left else { return }
        stamp = nil
        task?.cancel()
        task = nil
        stopped = nil
        state = .invalid(reason)
    }

    private func stop(_ item: TradeObject, code: Int) {
        guard !left, let reason = ProductStop.Reason(rawValue: code),
              reason != .jdUnsupported || item["platform"] as? String == "jd" else { return }
        stopped = reason
        if let entry = ProductStop(item: item, reason: reason, duringPurchase: true) {
            search.products.record(entry)
        }
    }

    private func reset() {
        stamp = nil
        task?.cancel()
        task = nil
        state = .loading
        stopped = nil
        owner = nil
    }

    private func leave() {
        left = true
        subscription?.cancel()
        changes?.cancel()
        reset()
    }
}

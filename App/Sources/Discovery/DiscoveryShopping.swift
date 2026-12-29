import CouliNetwork
import DesignSystem
import Foundation
import ProductSearch
import Purchase
import Router
import SwiftUI
import Trade

/// 榜单和收藏夹共用搜索列表的下单执行器。挂在路由上，登录、授权覆盖页面不销毁本次点击。
@MainActor
final class DiscoveryShopping: ObservableObject {
    @Published var stop: ProductStop?
    private(set) var purchase: OpenPurchaseController?
    private(set) var pending: AnyView?
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let client: ApiClient
    private let origin: String
    private var ended = false
    var binding: Binding<DiscoveryFeed>?

    init(search: AppSearch, destination: RouteDestination, client: ApiClient) {
        self.client = client
        origin = destination.route == DiscoveryFeed.ranking ? "HotRankList.list.buy" : "Favorites.list.buy"
        guard let trade = search.trade, !destination.readonly else { return }
        let controller = trade.makePurchase(
            for: destination,
            stopped: { [weak self] state, _ in self?.stop = state },
            updateCard: { [weak self] item, transform in self?.binding?.wrappedValue.patch(item, transform) },
            refetchCard: { [weak self] item, owner, merge in self?.refetch(item, owner, merge) }
        )
        purchase = controller
        pending = search.orders?.pendingSlot(for: destination, purchase: controller, trade: trade)
        let id = destination.id
        search.lifetimes.register(destination) { [weak self, weak trade] in
            self?.leave()
            trade?.pageLeft(id)
        }
    }

    func buy(_ row: DiscoveryFeed.Row) {
        guard !ended, !row.unavailable, let current = binding?.wrappedValue.rows.first(where: {
            $0.id == row.id && $0.rank == row.rank
        }), !current.unavailable, current.card["link_id"] as? String == row.card["link_id"] as? String else { return }
        purchase?.buy(current.card, spm: origin)
    }

    private func leave() {
        ended = true
        binding = nil
        for task in tasks.values {
            task.cancel()
        }
        tasks = [:]
    }

    private func refetch(
        _ item: TradeObject, _ owner: RequestOwnership?, _ merge: @escaping (TradeObject, TradeObject) -> TradeObject
    ) {
        guard !ended, let target = FavoriteTarget(card: item) else { return }
        let query = (item["item_ref"] as? String).map { "item_ref=" + DiscoveryFeed.encode($0) }
        let call = ApiCall(operationId: "getProduct", pathParams: ["product_key": target.key], query: query)
        let ticket = UUID()
        tasks[ticket] = Task { @MainActor [weak self, client] in
            let result = await client.send(call, isValid: { !Task.isCancelled }, sendAllowed: { true }, expected: owner)
            guard let self else { return }
            tasks[ticket] = nil
            guard !ended, !Task.isCancelled, case let .success(data, _, _) = result, let data,
                  let fresh = try? JSONSerialization.jsonObject(with: data) as? TradeObject,
                  FavoriteTarget(card: fresh) == target else { return }
            binding?.wrappedValue.patch(item) { merge($0, fresh) }
        }
    }
}

struct DiscoveryShoppingPage: View {
    @StateObject private var shopping: DiscoveryShopping
    let destination: RouteDestination
    let platforms: [String]
    let initial: String?
    @ObservedObject var me: AppMe

    init(destination: RouteDestination, platforms: [String], initial: String?, me: AppMe, search: AppSearch) {
        self.destination = destination
        self.platforms = platforms
        self.initial = initial
        self.me = me
        _shopping = StateObject(wrappedValue: DiscoveryShopping(search: search, destination: destination,
                                                                client: me.client))
    }

    var body: some View {
        let ranked = destination.route == DiscoveryFeed.ranking
        let content = DiscoveryList(
            destination: destination, owner: me.currentIdentity, platforms: platforms,
            initial: initial, gate: ranked ? me.rankReadGate : me.favoriteReadGate, shopping: shopping
        )
        .id(me.currentIdentity.key + "|" + platforms.joined(separator: ","))
        if let purchase = shopping.purchase {
            content
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let stop = shopping.stop {
                        let texts = AppSearchTexts()
                        ProductStopBanner(message: texts.text(stop.reason.messageKey),
                                          button: texts.text(stop.searchKey),
                                          close: texts.text("search.filter.sheet.close")) {
                            shopping.stop = nil
                            purchase.similar(stop.searchProduct)
                        } dismiss: {
                            shopping.stop = nil
                        }
                        .onAppear { CouliStatusAnnouncer.polite(texts.text(stop.reason.messageKey)) }
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let pending = shopping.pending {
                        pending
                    }
                }
                .purchaseOverlay(purchase, texts: AppSearchTexts(), host: .search, showsTimeoutBanner: true)
        } else {
            content
        }
    }
}

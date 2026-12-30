import Privacy
import Product
import Purchase
import Router
import Search
import SwiftUI
import Trade

/// 路由 Search（APP-06a；params q、platform 都可选）。自己的搜索栏，系统导航栏隐藏。
struct SearchRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject private var search: AppSearch

    @EnvironmentObject private var me: AppMe
    @EnvironmentObject private var agent: AppAgentSession
    @EnvironmentObject private var appConfig: AppConfig
    @EnvironmentObject private var privacy: PrivacyController

    var body: some View {
        let bridge = SearchEntryBridge(
            destination: destination, me: me, session: agent, config: appConfig, privacy: privacy,
            trade: search.trade, owner: me.currentIdentity
        )
        SearchRouteContent(search: search, destination: destination, entries: bridge.actions)
            .toolbar(.hidden, for: .navigationBar)
            .navigationBarBackButtonHidden(true)
    }
}

private struct SearchRouteContent: View {
    /// StateObject 的初始值只在页面第一次出现时求值：一个路由目的地只有一个执行器（出栈时由 AppSearch.lifetimes leave）。
    @StateObject private var config: SearchPageConfig

    let entries: SearchEntryActions

    init(search: AppSearch, destination: RouteDestination, entries: SearchEntryActions) {
        self.entries = entries
        _config = StateObject(wrappedValue: search.searchPage(destination))
    }

    var body: some View {
        if let purchase = config.purchaseController {
            SearchView(config: config, entries: entries)
                .purchaseOverlay(purchase, texts: config.texts, host: .search)
        } else {
            SearchView(config: config, entries: entries)
        }
    }
}

/// 路由 ProductDetail（APP-06a；params platform、product_key 必填，item_ref 可选）。
struct ProductDetailRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject private var search: AppSearch

    var body: some View {
        ProductRouteContent(search: search, destination: destination)
            .toolbar(.hidden, for: .navigationBar)
            .navigationBarBackButtonHidden(true)
            .couliToast($search.toast)
    }
}

private struct ProductRouteContent: View {
    @StateObject private var config: ProductPageConfig

    init(search: AppSearch, destination: RouteDestination) {
        _config = StateObject(wrappedValue: search.productPage(destination))
    }

    var body: some View {
        if let purchase = config.purchase, let shop = config.shop {
            ShopProductContent(config: config, purchase: purchase, shop: shop)
        } else if let purchase = config.purchase {
            ProductDetailScreen(config: config)
                .purchaseOverlay(purchase, texts: config.texts, host: .detail)
        } else {
            ProductDetailScreen(config: config)
        }
    }
}

private struct ShopProductContent: View {
    let config: ProductPageConfig
    let purchase: OpenPurchaseController
    @ObservedObject var shop: ProductShopController

    var body: some View {
        ProductDetailScreen(config: config)
            .purchaseOverlay(purchase, texts: config.texts, host: .detail)
            .disabled(shop.state.blocksPurchase)
            .modifier(ProductShopOverlay(controller: shop, texts: config.texts))
    }
}

extension ProductPageConfig {
    /// 购买、进店与商品弹层占用页面时，先前的提问按钮不能带走当前任务。
    var canAskAboutProduct: Bool {
        guard !presentingProductSheet, feedback?.isPresented != true, shop?.state.blocksPurchase != true else {
            return false
        }
        return purchase.map { !AppTrade.showsOverlay($0.state) } ?? true
    }

    func connectShop(purchase: OpenPurchaseController, trade: AppTrade, destination: UUID) {
        let shop = ProductShopController(purchase: purchase, currentProduct: { [weak self] in
            guard let snapshot = self?.controller.snapshot, snapshot.phase == .content,
                  snapshot.notice == nil, snapshot.purchase.allowsBuy else { return nil }
            return snapshot.product
        }, visible: { [weak self, weak trade, weak purchase] in
            guard let self, let purchase, trade?.isPageVisible(destination) == true else { return false }
            return !presentingProductSheet && feedback?.isPresented != true && !AppTrade.showsOverlay(purchase.state)
        })
        shop.onContact = onContact
        self.shop = shop
        trade.registerShop(shop, on: destination)
    }
}

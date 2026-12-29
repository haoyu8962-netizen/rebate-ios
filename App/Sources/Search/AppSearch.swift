import Clipboard
import Combine
import CouliNetwork
import DesignSystem
import Foundation
import Privacy
import Product
import ProductSearch
import Router
import Search
import SwiftUI
import Trade

/// 本页面打开的路由名（都在 routes.json 里登记；SearchWiringTests 逐个核对）。
enum AppSearchRoutes {
    static let search = "Search"
    static let productDetail = "ProductDetail"
    /// 【问问 AI】：AI 助手的 Tab 根路由（routes.json AgentChat）。
    static let agentChat = "AgentChat"
    static let all = [search, productDetail, agentChat]
}

/// 购买按钮的 spm（03 §4.7 page.module.slot；三端命名待统一，H10 同口径，TODO(N-28)）。
enum AppSearchSpm {
    static let productBottom = LoginPurchasePage.productSpm
    static let searchList = LoginPurchasePage.searchSpm

    // BR-ATTR-29：第三方页只能经原生识别到达商品页。来源在 App 内确定，不从外部参数读取。
    static func detail(_ destination: RouteDestination, path: [RouteDestination]) -> String {
        guard let index = path.firstIndex(where: { $0.id == destination.id }), index > 0,
              path[index - 1].route == RoutePolicy.externalPage else { return productBottom }
        return "external_page.bottom.buy"
    }
}

/// App 侧的搜索与商品详情（APP-06a）：组合 SearchController / ProductDetailController（ApiClient、AppConfig），给页面配置，
/// 接 Router（路由参数按 routes.json Search、ProductDetail），并在路由真正出栈时让执行器 leave（共性：出栈清理）。
@MainActor
final class AppSearch: ObservableObject {
    /// 页顶轻提示（Debug / Staging 的购买意图提示）。
    @Published var toast: CouliToastMessage?

    let history = SearchHistory()
    let products: ProductSession
    let favorites = FavoriteUpdates()
    let texts = AppSearchTexts()
    private let client: ApiClient
    private let config: AppConfig
    private let privacy: PrivacyController
    private let update: AppUpdate
    private let router: Router
    /// 撤回清理已完成（凭据可读；测试可换）。
    private let readable: @MainActor () -> Bool
    /// 购买（APP-06b）：每个详情页、搜索页一份 OpenPurchaseController；点击结果确认的平台状态并入卡片映射。
    /// nil = 不接购买（单测组合）：页面按 APP-06a 只到购买意图。
    let trade: AppTrade?
    let purchaseStatus: PurchaseStatusSource
    /// 路由真正出栈（返回、清栈、整栈替换）时执行 leave；只是被盖住不算（与 WebView 容器同一判定）。
    let lifetimes: WebRouteLifetimes
    /// 进程回收恢复（共性 20）：按路由身份保存页面状态并持久化，冷启动外壳出现后重开。
    let restoration: SearchRouteRestoration
    /// 剪贴板识别（APP-07）：SearchTyping 的粘贴入口与结果、详情页的 parse 卡种子。nil = 不接（单测组合）。
    /// 多卡弹层的商品卡与搜索卡用同一份平台购买状态（R3-01）。
    /// 订单（APP-08）：发起购买的页面上的待跟单卡（G07 ②）。nil = 不接（单测组合）。
    weak var orders: AppOrders?
    weak var clipboard: AppClipboard? {
        didSet {
            clipboard?.products = products
            clipboard?.purchaseSource = purchaseStatus
            share.clipboard = clipboard
        }
    }

    /// 分享商品页（APP-13s）：详情【分享赚】的入口判定与打开、ProductShare 页面配置。
    let share: AppShare

    init(
        network: AppNetwork, config: AppConfig, privacy: PrivacyController, routing: AppRouting, trade: AppTrade? = nil,
        restorationDefaults: UserDefaults = .standard,
        credentialsReadable: @escaping @MainActor () -> Bool = { PrivacyWithdrawalCleanup.runner.credentialsReadable }
    ) {
        readable = credentialsReadable
        client = network.client
        self.config = config
        self.privacy = privacy
        self.trade = trade
        products = trade?.products ?? ProductSession()
        purchaseStatus = trade.map { TradePurchaseStatusSource(config: config, overrides: $0.overrides) } ?? config
        router = routing.router
        update = routing.update
        lifetimes = WebRouteLifetimes(router: router)
        share = AppShare(network: network, router: router, lifetimes: lifetimes)
        restoration = SearchRouteRestoration(router: router, defaults: restorationDefaults)
        // 页面恢复接在启动协调上（R2-03）：等本轮强更检查有结果或等满 5 秒、外壳就绪后才执行。
        restoration.purchases.attach(client: client, routing: routing, readable: readable)
        restoration.attach(to: routing)
    }

    func searchPage(_ destination: RouteDestination) -> SearchPageConfig {
        let controller = SearchController(api: client, config: config, products: products)
        let page = SearchPageConfig(
            controller: controller, history: history, texts: texts,
            initialQuery: destination.params["q"]?.stringValue,
            initialPlatform: destination.params["platform"]?.stringValue,
            restored: SearchPageState.decode(restoration.pageState(for: destination.id)),
            purchase: purchaseStatus
        )
        let router = router
        let id = destination.id
        wireSuggestions(page, id: id, controller: controller)
        page.onStateChange = { [restoration] state in restoration.save(state.encoded(), for: id) }
        // 出栈：作废请求、恢复目标与延迟保存（购买执行器一并 leave）。进后台：先同步保存本页最新状态（R3F-03）。
        let trade = trade
        lifetimes.register(destination) { [weak controller, weak page] in
            controller?.leave()
            page?.leave()
            trade?.pageLeft(id)
        }
        restoration.registerFlush(for: id) { [weak page] in page?.flushState() }
        privacy.$state.map { $0.decision != .consented }.removeDuplicates().assign(to: &page.$basicMode)
        page.requestFullFunction = { [weak privacy] in privacy?.requestFullFunction() }
        page.allowsKeyword = SearchInput.isKeyword
        clipboard?.connectSearch(page, id: id)
        page.onOpenProduct = { platform, key, ref in
            var values: [String: JSONValue] = ["platform": .string(platform), "product_key": .string(key)]
            if let ref, !ref.isEmpty {
                values["item_ref"] = .string(ref)
            }
            router.open(RouteRequest(route: AppSearchRoutes.productDetail, values: values, from: .inApp))
        }
        // 列表卡的购买（APP-06b）：open 流程直接在搜索页执行（8 秒超时条、同键重试，共性第 29 条）；卡片写回只换那一张。
        if let trade {
            let purchase = trade.makePurchase(
                for: destination,
                stopped: { [weak page] stop, _ in page?.stopped = stop },
                updateCard: { [weak controller] target, transform in
                    guard let key = target["product_key"] as? String else { return }
                    controller?.updateItem(productKey: key, platform: target["platform"] as? String, transform)
                },
                refetchCard: { [weak controller] in Self.refetch(controller, $0, $1, $2) }
            )
            page.purchaseController = purchase
            controller.onResultSourceChanged = { [weak purchase] in purchase?.purchaseSourceChanged() }
            page.pendingTrack = orders?.pendingSlot(for: destination, purchase: purchase, trade: trade)
            bindLoginPurchase(purchase, destination: destination)
            page.onBuy = { [weak purchase] item in purchase?.buy(item, spm: AppSearchSpm.searchList) }
            page.onSimilar = { [weak purchase] item in purchase?.similar(item) }
        }
        return page
    }

    private func wireSuggestions(_ page: SearchPageConfig, id: UUID, controller: SearchController) {
        page.topContent = AnyView(PlacementView(destination: id, slot: .search))
        page.openShortcut = { [weak self] target in
            self?.openShortcut(target, origin: id) == true
        }
        page.loadHotWords = { [weak self, weak controller] in
            guard let controller else { return nil }
            return await self?.loadHotWords(id: id, controller: controller)
        }
    }

    /// 当前匿名白名单不含此操作。仅在完整隐私模式读取，归属比较不额外读取令牌。
    private func loadHotWords(id: UUID, controller: SearchController) async -> SearchHotWords? {
        let owner = client.currentOwnership(credentialsReadable: false).sessionOnly
        return await SearchHotWords.load(api: client, expected: owner) { [weak self, weak controller] in
            guard let self, let controller, router.path.last?.id == id,
                  !controller.snapshot.blocked,
                  !controller.snapshot.tabs.isEmpty, privacy.state.decision == .consented,
                  readable() else { return false }
            return client.currentOwnership(credentialsReadable: false).sessionOnly == owner
        }
    }

    /// 列表卡的补齐（r3f NEW-03）：只换那一张；购买尝试的固定归属原样交给 SearchController → 网络层只比较。
    static func refetch(
        _ controller: SearchController?, _ target: [String: Any], _ request: RequestOwnership?,
        _ merge: @escaping ([String: Any], [String: Any]) -> [String: Any]
    ) {
        guard let key = target["product_key"] as? String else { return }
        let ref = target["item_ref"] as? String
        controller?.refetchItem(productKey: key, itemRef: ref, platform: target["platform"] as? String,
                                expected: request, merge: merge)
    }

    /// 商品卡映射的上下文（是否登录、隐私模式）。基本模式或撤回清理未完成（凭据不可读）时按未登录，**不读令牌**
    /// （APP-08 iOS 第五次修复，既有旁路）。
    static func productContext(
        client: ApiClient, privacy: PrivacyController, readable: @MainActor () -> Bool
    ) -> [String: Any] {
        let basic = privacy.state.decision == .basicMode
        return [
            "loggedIn": !basic && readable() && client.isolatedSessionScope != nil,
            "privacy": basic ? "basic" : "consented",
        ]
    }

    func productPage(_ destination: RouteDestination) -> ProductPageConfig {
        let client = client
        let privacy = privacy
        let readable = readable
        let controller = ProductDetailController(
            api: client,
            platform: destination.params["platform"]?.stringValue ?? "",
            productKey: destination.params["product_key"]?.stringValue ?? "",
            itemRef: destination.params["item_ref"]?.stringValue,
            purchase: purchaseStatus, products: products
        ) {
            Self.productContext(client: client, privacy: privacy, readable: readable)
        }
        let purchase = trade?.makePurchase(
            for: destination,
            updateCard: { [weak controller] _, transform in controller?.updateProduct(transform) },
            refetchCard: { [weak controller] _, request, merge in controller?.refetch(expected: request, merge: merge) }
        )
        let trade = trade
        let destinationId = destination.id
        // 待跟单卡归属在创建其他可选能力前固定。反馈入口检查会读取此刻会话，不能反过来决定卡片归属。
        let pending = orders?.pendingSlot(for: destination, purchase: purchase, trade: trade)
        wireShop(purchase, product: controller, id: destinationId)
        let trend = priceTrend(controller)
        let feedback = productFeedback(controller, id: destinationId)
        let favorite = favoriteAction(controller, destination: destination)
        lifetimes.register(destination) { [weak controller, weak trend, weak feedback, weak favorite] in
            favorite?.leave()
            feedback?.leave()
            controller?.leave()
            trend?.leave()
            trade?.pageLeft(destinationId)
        }
        // 剪贴板 parse 只有 1 张卡时的进程内种子（APP-07 G09）：沿用 parse 卡的 link_id，不重取
        if let key = destination.params["product_key"]?.stringValue,
           let seed = clipboard?.seeds.claim(destination.id, productKey: key, platform: controller.platform) {
            controller.startSeeded(seed)
        }
        let page = ProductPageConfig(controller: controller, texts: texts)
        page.showJDPlus = Self.detailFlag("jd_plus_note", features: config.store.value(key: "features"))
        page.priceTrend = trend
        page.feedback = feedback
        page.gallery = ProductGallerySource(texts: AppShareTexts(), fetch: { try await ShareImageDownload.fetch($0) })
        page.favoriteEntry = favorite?.entry
        page.purchase = purchase
        page.pendingTrack = pending
        wireProductActions(page, destination: destination)
        // 购买（APP-06b）：open 流程、TradeJump、JumpTip、AuthSheet、link_jump 上报都在 OpenPurchaseController。
        let spm = AppSearchSpm.detail(destination, path: router.path)
        bindLoginPurchase(purchase, destination: destination)
        page.onBuyIntent = { [weak purchase] product in purchase?.buy(product, spm: spm) }
        return page
    }

    private func bindLoginPurchase(_ purchase: OpenPurchaseController?, destination: RouteDestination) {
        guard let purchase else { return }
        let id = destination.id
        restoration.purchases.bind(
            purchase, destination: destination, config: config, update: update
        ) { [weak restoration, weak trade, weak update] in
            restoration?.canContinueLoginPurchase == true && trade?.canBeginOnPage(id) == true &&
                update?.ui.showPrompt == false && trade?.isPageVisible(id) == true
        }
    }

    /// 详情页的问 AI（带商品上下文）与【分享赚】入口。
    private func wireProductActions(_ page: ProductPageConfig, destination: RouteDestination) {
        let router = router
        page.onSimilar = { [weak router] product in
            let params = OpenPurchaseController.similarParams(product).mapValues { JSONValue.string($0) }
            router?.open(RouteRequest(route: AppSearchRoutes.search, values: params, from: .inApp))
        }
        page.onResearch = {
            router.close(destination)
            if router.path.last?.route != AppSearchRoutes.search {
                router.open(RouteRequest(route: AppSearchRoutes.search, from: .inApp))
            }
        }
        page.showAgent = config.agentAccess.available
        page.onAskAI = {
            let values: [String: JSONValue] = destination.params["product_key"].map {
                ["context": .object(["product_key": $0])]
            } ?? [:]
            router.open(RouteRequest(route: AppSearchRoutes.agentChat, values: values, from: .inApp))
        }
        // 【分享赚】（APP-13s）：只在本构建的 Router 能打开 ProductShare 时给（内测 / Release 包 since 为 null，不画入口）
        if share.available {
            let share = share
            let destinationId = destination.id
            page.canShare = share.shareable
            page.onShare = { product in share.open(from: product, origin: destinationId) }
        }
    }
}

extension AppSearch {
    private func priceTrend(_ controller: ProductDetailController) -> PriceTrendController {
        PriceTrendController(api: client, platform: controller.platform,
                             productKey: controller.productKey) { [client, privacy, readable] in
            guard privacy.state.decision == .consented, readable() else { return nil }
            return client.currentOwnership(credentialsReadable: false).sessionOnly
        }
    }

    /// 缺省开启，服务端明确关停时隐藏入口并作废打开的反馈。
    static func feedbackEnabled(features: String?) -> Bool {
        detailFlag("product_feedback", features: features)
    }

    static func detailFlag(_ name: String, features: String?) -> Bool {
        guard let features else { return true }
        guard let raw = try? JSONSerialization.jsonObject(with: Data(features.utf8)) as? [String: Any] else {
            return false
        }
        guard let values = raw["flags"] else { return true }
        guard let flags = values as? [String: Any] else { return false }
        guard let value = flags[name] else { return true }
        guard let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { return false }
        return flag.boolValue
    }

    private func productFeedback(_ detail: ProductDetailController, id: UUID) -> ProductFeedbackController {
        let feedback = ProductFeedbackController(
            api: client, config: config,
            currentOwner: { [weak self] in
                guard let self, privacy.state.decision == .consented, readable(),
                      Self.feedbackEnabled(features: config.store.value(key: "features")) else { return nil }
                return client.currentOwnership(credentialsReadable: true)
            },
            currentQuote: { [weak detail, texts] in
                guard let detail, let product = detail.snapshot.product,
                      product["platform"] as? String == detail.platform,
                      product["product_key"] as? String == detail.productKey else { return nil }
                let card = ProductCardMapper.map(product, texts: texts.text, buyEnabled: detail.canBuy)
                let data = ProductCardMapper.applyPurchaseStatus(
                    card.data, statusRaw: detail.snapshot.purchase.rawValue, texts: texts.text
                )
                return ProductFeedbackQuote(
                    product: product, showingSingleRebate: data.rebate.kind == .amount && !data.rebateNotLaunched
                )
            }
        )
        feedback.applyRefresh = { [weak detail] fresh, quote in
            detail?.updateProduct { current in
                guard current["link_id"] as? String == quote.linkId else { return current }
                return fresh
            }
        }
        feedback.onSent = { [weak self] in
            guard let self, router.path.last?.id == id else { return }
            toast = CouliToastMessage(texts.text("feedback.sent"))
        }
        return feedback
    }
}

extension AppSearch {
    private func favoriteAction(_ controller: ProductDetailController,
                                destination: RouteDestination) -> DetailFavorite? {
        guard DetailFavorite.canOffer(on: destination, basic: privacy.state.decision == .basicMode),
              DetailFavorite.available(router),
              let target = FavoriteTarget(platform: controller.platform, key: controller.productKey) else { return nil }
        return DetailFavorite(
            target: target, origin: destination.id, client: client, privacy: privacy,
            router: router, updates: favorites, readable: readable,
            canWrite: { [update] in
                !destination.readonly || AppNetwork.networkUpdate(update.routerStatus) == UpdateRaw.supported
            }, notify: { [weak self] key in
                let label = DiscoveryTexts.text(key)
                let success = key == "favorite.added" || key == "favorite.removed"
                self?.toast = CouliToastMessage(label.isEmpty ? DiscoveryTexts.text("favorite.failed") : label,
                                                icon: success ? .success : .info)
            }
        )
    }
}

extension AppSearch {
    private func wireShop(
        _ purchase: OpenPurchaseController?,
        product controller: ProductDetailController,
        id destinationId: UUID
    ) {
        purchase?.shopCurrent = { [weak controller, weak trade] entry in
            guard let controller, let product = controller.snapshot.product, let trade,
                  controller.snapshot.phase == .content,
                  controller.productKey == entry.productKey, controller.platform == entry.platform,
                  controller.snapshot.purchase.allowsBuy, trade.canBeginOnPage(destinationId)
            else { return false }
            return ProductShop(product)?.entry == entry
        }
    }
}

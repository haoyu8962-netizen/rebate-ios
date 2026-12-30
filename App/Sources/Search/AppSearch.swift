import BridgeHost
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

/// App 侧的搜索与商品详情（APP-06a）：组合 SearchController / ProductDetailController（ApiClient、AppConfig），给页面配置，
/// 接 Router（路由参数按 routes.json Search、ProductDetail），并在路由真正出栈时让执行器 leave（共性：出栈清理）。
@MainActor
final class AppSearch: ObservableObject {
    /// 页顶轻提示（Debug / Staging 的购买意图提示）。
    @Published var toast: CouliToastMessage?

    let history = SearchHistory()
    let texts = AppSearchTexts()
    private let client: ApiClient
    /// 栈里的游客搜索页和登录后新开的详情共用同一份纠错。登录换代时由它清空旧记录。
    private let currentProducts: ProductSessionUpdates

    private let sessionDidChange: AnyPublisher<Void, Never>
    private let config: AppConfig
    private let privacy: PrivacyController
    private let router: Router
    /// 未安装剪贴板组件的组合也要按新搜索目的地隔离原商品，不传入路由和 API。
    private var localExclusion: (id: UUID, key: String)?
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
            clipboard?.purchaseSource = purchaseStatus
            clipboard?.productUpdates = { [weak self] in self?.currentProducts }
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
        currentProducts = ProductSessionUpdates { [weak client = network.client] in client?.sessionGeneration ?? 0 }
        sessionDidChange = routing.$sessionRevision.dropFirst().map { _ in () }.eraseToAnyPublisher()
        self.config = config
        self.privacy = privacy
        self.trade = trade
        purchaseStatus = trade.map { TradePurchaseStatusSource(config: config, overrides: $0.overrides) } ?? config
        router = routing.router
        lifetimes = WebRouteLifetimes(router: router)
        share = AppShare(network: network, router: router, lifetimes: lifetimes)
        restoration = SearchRouteRestoration(router: router, defaults: restorationDefaults)
        // 页面恢复接在启动协调上（R2-03）：等本轮强更检查有结果或等满 5 秒、外壳就绪后才执行。
        restoration.attach(to: routing)
    }

    func searchPage(_ destination: RouteDestination) -> SearchPageConfig {
        let controller = SearchController(api: client, config: config, productUpdates: currentProducts)
        let page = SearchPageConfig(
            controller: controller, history: history, texts: texts,
            initialQuery: destination.params["q"]?.stringValue,
            initialPlatform: destination.params["platform"]?.stringValue,
            restored: SearchPageState.decode(restoration.pageState(for: destination.id)),
            purchase: purchaseStatus
        )
        let router = router
        let id = destination.id
        page.loadHotWords = { [weak self, weak controller] in
            guard let controller else { return nil }
            return await self?.loadHotWords(id: id, controller: controller)
        }
        page.onStateChange = { [restoration] state in restoration.save(state.encoded(), for: id) }
        // 出栈：作废请求、恢复目标与延迟保存（购买执行器一并 leave）。进后台：先同步保存本页最新状态（R3F-03）。
        let trade = trade
        lifetimes.register(destination) { [weak controller, weak page] in
            controller?.leave()
            page?.leave()
            trade?.pageLeft(id)
        }
        restoration.registerFlush(for: id) { [weak page] in page?.flushState() }
        page.onBack = { router.close(destination) }
        page.allowsPaste = privacy.state.decision == .consented
        page.containsLink = AppClipboard.isLookupText
        installSearchInputs(page, id: id)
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
                updateCard: { [weak controller] target, transform in
                    guard let key = target["product_key"] as? String else { return }
                    controller?.updateItem(productKey: key, transform)
                },
                refetchCard: { [weak controller] in Self.refetch(controller, $0, $1, $2) }
            )
            page.purchaseController = purchase
            page.pendingTrack = orders?.pendingSlot(for: destination, purchase: purchase, trade: trade)
            page.onBuy = { [weak purchase] item in purchase?.buy(item, spm: AppSearchSpm.searchList) }
            page.onSimilar = { [weak purchase] item in purchase?.similar(item) }
        }
        return page
    }

    private func installSearchInputs(_ page: SearchPageConfig, id: UUID) {
        clipboard?.installSearchPaste(page, id: id)
        if localExclusion?.id == id {
            page.initialExcludedProductKey = localExclusion?.key
            localExclusion = nil
        }
    }

    /// 当前匿名白名单不含此操作。仅在完整隐私模式读取，归属比较不额外读取令牌。
    private func loadHotWords(id: UUID, controller: SearchController) async -> SearchHotWords? {
        // 只在初次输入时请求。已取到的热词可在修改搜索词时继续做本地匹配。
        guard controller.snapshot.phase == .idle else { return nil }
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
        controller?.refetchItem(productKey: key, itemRef: ref, expected: request, merge: merge)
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

    private func makePriceTrend(for controller: ProductDetailController) -> ProductPriceTrendController {
        let client = client
        let privacy = privacy
        let readable = readable
        // 价格历史不在基本模式的匿名白名单内。只固定当前会话世代，展开前不读取凭据。
        let owner = client.currentOwnership(credentialsReadable: false).sessionOnly
        return ProductPriceTrendController(
            api: client, platform: controller.platform, productKey: controller.productKey, expected: owner
        ) {
            privacy.state.decision == .consented && readable()
                && client.currentOwnership(credentialsReadable: false).sessionOnly == owner
        }
    }

    private func observeTrendSession(_ page: ProductPageConfig) -> AnyCancellable {
        sessionDidChange.sink { [weak self, weak page] in
            MainActor.assumeIsolated {
                guard let self, let page, let old = page.priceTrend, !old.checkAccess() else { return }
                old.leave()
                // 新会话从折叠态开始，仍然只在用户手动展开时读取。相同会话同步不改变历史选中日。
                page.priceTrend = self.makePriceTrend(for: page.controller)
            }
        }
    }

    /// 由配置、隐私与会话共同决定是否显示反馈。切换账户后重新实例化，不把草稿或幂等键带给新登录。
    private func observeFeedback(_ page: ProductPageConfig) -> AnyCancellable {
        let enabled = config.$snapshotJson.map {
            WebConfigReader.flag(configJson: $0, name: "product_feedback", defaultValue: false)
        }.removeDuplicates()
        let consented = privacy.$state.map { $0.decision == .consented }.removeDuplicates()
        return Publishers.CombineLatest3(enabled, consented, sessionDidChange.prepend(()))
            .sink { [weak self, weak page] enabled, consented, _ in
                MainActor.assumeIsolated {
                    guard let self, let page else { return }
                    guard enabled, consented, self.readable() else {
                        page.feedback?.leave()
                        page.feedback = nil
                        return
                    }
                    guard page.feedback?.checkAccess() != true else { return }
                    page.feedback = self.makeFeedback(for: page.controller)
                }
            }
    }

    private func makeFeedback(for controller: ProductDetailController) -> ProductFeedbackController {
        let expected = client.currentOwnership(credentialsReadable: true)
        return ProductFeedbackController(
            api: client, platform: controller.platform, productKey: controller.productKey, expected: expected
        ) { [weak self] in
            guard let self, privacy.state.decision == .consented, readable(),
                  WebConfigReader.flag(configJson: config.snapshotJson, name: "product_feedback", defaultValue: false)
            else { return false }
            return client.currentOwnership(credentialsReadable: true) == expected
        }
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
            purchase: purchaseStatus, productUpdates: currentProducts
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
        let page = ProductPageConfig(controller: controller, texts: texts)
        config.$snapshotJson
            .map { WebConfigReader.flag(configJson: $0, name: "jd_plus_note", defaultValue: false) }
            .removeDuplicates()
            .assign(to: &page.$showJDPlusNote)
        page.priceTrend = makePriceTrend(for: controller)
        let observation = observeTrendSession(page)
        let feedback = observeFeedback(page)
        let agent = observeAgent(page, destination: destination)
        lifetimes.register(destination) { [weak controller, weak page] in
            agent.cancel()
            observation.cancel()
            feedback.cancel()
            page?.feedback?.leave()
            controller?.leave()
            page?.priceTrend?.leave()
            trade?.pageLeft(destinationId)
        }
        // 识别卡直接展示。仅为本次身份补取详情专有字段，购买仍沿用 parse 卡的 link_id。
        if let key = destination.params["product_key"]?.stringValue,
           let seed = clipboard?.seeds.claim(destination.id, productKey: key) {
            controller.startSeeded(seed) { [weak self] in self?.detailOwner }
        }
        page.purchase = purchase
        page.pendingTrack = orders?.pendingSlot(for: destination, purchase: purchase, trade: trade)
        let router = router
        page.onBack = { router.close(destination) }
        wireProductSearch(page, destination: destination)
        wireShare(page, destination: destination)
        wireProductActions(page, destinationId: destinationId)
        return page
    }

    private func wireProductActions(_ page: ProductPageConfig, destinationId: UUID) {
        let purchase = page.purchase
        if let trade, let contact = trade.customerService {
            page.onContact = { [weak router, weak trade, weak page] in
                guard router?.path.last?.id == destinationId, trade?.isPageVisible(destinationId) == true,
                      page?.presentingProductSheet == false else { return }
                contact(AppSearchRoutes.productDetail)
            }
        }
        if let purchase, let trade {
            page.connectShop(purchase: purchase, trade: trade, destination: destinationId)
        }
        // 购买（APP-06b）：open 流程、TradeJump、JumpTip、AuthSheet、link_jump 上报都在 OpenPurchaseController。
        page.onBuyIntent = { [weak page, weak purchase] product in
            guard let page, !page.presentingProductSheet, page.shop?.state.blocksPurchase != true else { return }
            purchase?.buy(product, spm: AppSearchSpm.productBottom)
        }
        page.onSimilar = { [weak purchase] product in purchase?.similar(product) }
    }
}

private extension AppSearch {
    var detailOwner: RequestOwnership? {
        guard privacy.state.decision == .consented, readable() else { return nil }
        let identity = client.identitySnapshot(credentialsReadable: true)
        guard identity.known, !identity.member || (identity.account != nil && client.isolatedSessionScope == "full")
        else { return nil }
        return identity.request
    }

    func wireProductSearch(_ page: ProductPageConfig, destination: RouteDestination) {
        let controller = page.controller
        let router = router
        let platform = controller.platform
        page.searchAlternative = { title in
            let correction = LookupCorrection(title: title, platform: platform, fromCard: true)
            return (correction.title, correction.actionTitle)
        }
        page.onResearch = { [weak self, weak controller] in
            guard let self, let controller, router.path.last?.id == destination.id else { return }
            if let notice = controller.snapshot.notice {
                openAlternative(notice, controller: controller, origin: destination.id)
                return
            }
            router.close(destination)
            if router.path.last?.route != AppSearchRoutes.search {
                router.open(RouteRequest(route: AppSearchRoutes.search, from: .inApp))
            }
        }
    }

    func openAlternative(_ notice: ProductEntryNotice, controller: ProductDetailController, origin: UUID) {
        let correction = LookupCorrection(title: notice.title, platform: controller.platform, fromCard: true)
        guard let platform = correction.platform else { return }
        var params: [String: JSONValue] = ["platform": .string(platform)]
        if !correction.query.isEmpty {
            params["q"] = .string(correction.query)
        }
        router.open(RouteRequest(route: AppSearchRoutes.search, values: params, from: .inApp))
        guard let opened = router.path.last, opened.route == AppSearchRoutes.search,
              opened.id != origin, router.path.dropLast().last?.id == origin else { return }
        if let clipboard {
            clipboard.rememberSearchExclusion(controller.productKey, for: opened.id)
        } else {
            localExclusion = (opened.id, controller.productKey)
            lifetimes.register(opened) { [weak self] in
                if self?.localExclusion?.id == opened.id {
                    self?.localExclusion = nil
                }
            }
        }
    }

    /// 商品页可跨登录保留。每次新会话确认开放后重新签发点击，旧会话的按钮不再有效。
    func observeAgent(_ page: ProductPageConfig, destination: RouteDestination) -> AnyCancellable {
        config.$agentAccess.map(\.available).removeDuplicates().sink { [weak self, weak page] active in
            MainActor.assumeIsolated {
                guard let search = self, let page else { return }
                guard active, !destination.readonly, let owner = search.detailOwner,
                      let key = destination.params["product_key"] else {
                    page.onAskAI = {}
                    page.showAgent = false
                    return
                }
                page.onAskAI = { [weak search, weak page] in
                    guard let search, let page, page.showAgent, search.config.agentAccess.available,
                          search.router.path.last?.id == destination.id, search.detailOwner == owner,
                          search.trade?.isPageVisible(destination.id) != false,
                          page.canAskAboutProduct else { return }
                    search.router.open(RouteRequest(route: AppSearchRoutes.agentChat,
                                                    values: ["context": .object(["product_key": key])], from: .inApp))
                }
                page.showAgent = true
            }
        }
    }

    func wireShare(_ page: ProductPageConfig, destination: RouteDestination) {
        // 【分享赚】（APP-13s）：只在本构建的 Router 能打开 ProductShare 时给（内测 / Release 包 since 为 null，不画入口）
        if share.available {
            let share = share
            let destinationId = destination.id
            let client = client
            let owner = client.currentOwnership(credentialsReadable: false).sessionOnly
            page.canShare = { product in
                client.currentOwnership(credentialsReadable: false).sessionOnly == owner && share.shareable(product)
            }
            page.onShare = { product in
                guard client.currentOwnership(credentialsReadable: false).sessionOnly == owner else { return }
                share.open(from: product, origin: destinationId)
            }
        }
    }
}

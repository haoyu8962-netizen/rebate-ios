import DesignSystem
import ProductSearch
import SwiftUI
import Trade

/// 商品详情使用详情专属报价区。券与返利说明只读当前回包，不复核、不转链。
/// 授权、分享资格、下单复核和购买回调都由原有执行器负责。
public struct ProductDetailScreen: View {
    @ObservedObject private var config: ProductPageConfig
    @ObservedObject private var controller: ProductDetailController
    /// 购买按钮的读屏焦点：购买弹层关闭后回到这里（A11yFocusAuthSheet「返回」）。
    @AccessibilityFocusState private var buyFocused: Bool

    public init(config: ProductPageConfig) {
        self.config = config
        controller = config.controller
    }

    private var texts: SearchTexts {
        config.texts
    }

    public var body: some View {
        VStack(spacing: 0) {
            NavBar(
                title: texts.text(ProductKeys.title), backLabel: texts.text(ProductKeys.back), onBack: config.onBack
            )
            .background(CouliColor.backgroundCanvas)
            GeometryReader { proxy in
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(\.productSafeAreaBottom, proxy.safeAreaInsets.bottom)
                    .overlay(alignment: .top) {
                        if let feedback = config.feedback {
                            ProductFeedbackNotice(controller: feedback, texts: texts)
                        }
                    }
            }
        }
        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
        .accessibilityElement(children: config.presentingProductSheet ? .ignore : .contain)
        .accessibilityHidden(config.presentingProductSheet)
        .onChange(of: controller.snapshot.notice != nil) { unavailable in
            if unavailable {
                config.removeUnavailableContent(entirePage: true)
            }
        }
        .modifier(PoliteStatusAnnouncer(
            active: controller.snapshot.notice?.afterPurchase == true, text: texts.text("error.30141")
        ))
        .task { controller.start() }
    }

    @ViewBuilder private func content() -> some View {
        let snapshot = controller.snapshot
        if let notice = snapshot.notice {
            ProductRecoveryView(
                notice: notice, text: config.searchAlternative(notice.title),
                message: texts.text(notice.reason == .offShelf ? "error.30141" : "no_rebate.notice"),
                onSearch: config.onResearch
            ) { assistantEntry }
        } else {
            regularContent(snapshot)
        }
    }

    @ViewBuilder private func regularContent(_ snapshot: ProductSnapshot) -> some View {
        switch snapshot.phase {
        case .loading:
            ProductDetailSkeleton(accessibilityLabel: texts.text("search.loading"))
                .accessibilityIdentifier("product.loading")
        case .error:
            errorView(snapshot)
        case .content:
            if let product = snapshot.product, let view = snapshot.view {
                loaded(product, view: view)
            }
        }
    }

    @ViewBuilder private func errorView(_ snapshot: ProductSnapshot) -> some View {
        let error = snapshot.error
        let message = SearchErrorText.text(error, texts: texts, currentPlatform: controller.platform)
        if error?.code == ProductKeys.refExpiredCode {
            EmptyState(
                icon: .alert, title: message, actionTitle: texts.text(ProductKeys.research), action: config.onResearch
            )
            .accessibilityIdentifier("product.refExpired")
        } else {
            ErrorState(title: message, retryTitle: texts.text(ProductKeys.retry)) {
                controller.retry()
            }
            .disabled(snapshot.retryBlocked)
            .accessibilityIdentifier("product.error")
        }
    }

    private func loaded(_ product: [String: Any], view: ProductDetailView) -> some View {
        // BR-PRICE-09：兼容字段留在请求快照中，详情的任何展示层都不读取返后价。
        var displayed = product
        displayed.removeValue(forKey: "est_net_price_fen")
        var mapping = ProductCardMapper.map(displayed, texts: texts.text, buyEnabled: view.buyEnabled)
        // 平台购买状态（R2-01、R3-02）：按钮置灰；明确 not_launched 时大卡不显示返利金额与预估返后。
        mapping.data = ProductCardMapper.applyPurchaseStatus(
            mapping.data, statusRaw: controller.snapshot.purchase.rawValue, texts: texts.text
        )
        return VStack(spacing: 0) {
            ScrollView {
                column(product, mapping: mapping, view: view)
            }
            if let pendingTrack = config.pendingTrack {
                pendingTrack
                    .frame(maxWidth: ProductLayout.maxContentWidth)
                    .frame(maxWidth: .infinity)
            }
            if let purchase = config.purchase {
                ProductPurchaseBar(purchase: purchase, texts: texts, buyFocus: $buyFocused) { state in
                    bottomBar(product, mapping: mapping, purchase: state)
                }
            } else {
                bottomBar(product, mapping: mapping, purchase: nil)
            }
        }
    }

    /// 可滚内容列：主图、报价与商品操作、独立价格走势、店铺。
    private func column(
        _ product: [String: Any], mapping: ProductCardMapping, view: ProductDetailView
    ) -> some View {
        let title = product["title"] as? String ?? ""
        // BR-TEXT-17：ad_label 非 null 原样角标（G-D04；空串按无，不 trim）。
        let adLabel = (product["ad_label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let compare = product["no_rebate_cause"] as? String == "price_compare"
        let offer = ProductOffer(
            product: product, mapping: mapping, view: view, texts: texts,
            showJDPlusNote: config.showJDPlusNote
        )
        return VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            ProductGallery(
                product: product,
                accessibilityLabel: texts.format(ProductKeys.image, ["title": title]),
                adLabel: adLabel, texts: texts,
                onPresent: { config.setPresented(.gallery, $0) }
            )
            ProductOfferCard(
                offer: offer,
                texts: texts,
                onAskAI: config.showAgent ? config.onAskAI : nil,
                onContact: config.onContact,
                onPresent: { config.setPresented(.offer, $0) },
                rebateOverride: compare ? AnyView(compareReason(product)) : nil
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("product.header")
            if !view.priceUnavailable, let trend = config.priceTrend, let quote = trend.quote(for: product) {
                ProductPriceTrendPanel(model: trend, quote: quote, texts: texts)
                    .id(ObjectIdentifier(trend))
            }
            if offer.hasPrice, let feedback = config.feedback {
                ProductFeedbackEntry(
                    controller: feedback, product: product, texts: texts,
                    showsRebate: !compare && !mapping.data.amountHidden && !mapping.data.rebateNotLaunched,
                    onPresent: { config.setPresented(.feedback(ObjectIdentifier(feedback)), $0) }
                )
                .id(ObjectIdentifier(feedback))
            }
            shopRow(offer)
        }
        .frame(maxWidth: ProductLayout.maxContentWidth)
        .couliProbe("product.content", role: "column")
        .onChange(of: offer.hasPrice) { hasPrice in
            if !hasPrice {
                config.removeUnavailableContent(entirePage: false)
            }
        }
        .padding(.top, CouliSpacing.s2)
        .padding(.horizontal, CouliSpacing.s4)
        .padding(.bottom, CouliSpacing.s4)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func shopRow(_ offer: ProductOffer) -> some View {
        if let shop = offer.shop {
            if let entry = config.shop, entry.available {
                ProductShopEntry(shop: shop, entry: entry, texts: texts)
            } else {
                ProductOfferShop(shop: shop)
            }
        }
    }

    /// 比价原因行（ProductPriceCompareCancelled-v2；APP-06b 共性第 15 条：卡片上有 no_rebate_cause=price_compare 就显示，首次进入也有）：
    /// 放在价格大卡内返利标签的位置（§2.3），回调不变。
    private func compareReason(_ product: [String: Any]) -> some View {
        ProductCompareReasonRow(
            reason: texts.text(ProductKeys.compareReason),
            similarTitle: texts.text(ProductKeys.similar)
        ) {
            config.onSimilar(product)
        }
    }

    /// 底栏（§2.6）。购买按钮按平台购买状态（features.platform_status，R2-01；已由 applyPurchaseStatus 并入 mapping）：维护中置灰
    /// 「稍后再试」，未开放置灰「{平台}返利即将开放」；配置变化时随执行器发布刷新，点击时执行器再核对一次。
    private func bottomBar(
        _ product: [String: Any], mapping: ProductCardMapping, purchase: PurchaseState?
    ) -> some View {
        var state = mapping.data.buyState
        if state == .normal, let purchase {
            // 购买在途：按钮加载态；42901 限流：置灰（APP-06b，共性第 11 条）
            if purchase.phase == .loading {
                state = .loading
            } else if purchase.rateLimited {
                state = .disabled
            }
        }
        let notInstalled = state == .normal && purchase?.notInstalled == true
        let copyTpwd = notInstalled && purchase?.notInstalledTpwd == true
        return ProductBottomBarShell {
            if notInstalled, !copyTpwd {
                // 没有可用口令时只有安装说明，不能把它画成可执行复制或外跳的购买按钮。
                installationNote.accessibilityFocused($buyFocused)
            } else if copyTpwd {
                VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                    installationNote
                    barRow(product, mapping: mapping, state: state, copyTpwd: true)
                }
            } else {
                barRow(product, mapping: mapping, state: state, copyTpwd: false)
            }
        }
    }

    @ViewBuilder private var assistantEntry: some View {
        if config.showAgent {
            ProductBarEntry(icon: .chat, title: texts.text(ProductKeys.askAI), probeID: "product.askAI",
                            action: config.onAskAI)
                .accessibilityIdentifier("product.askAI")
        }
    }

    private var installationNote: some View {
        ProductNotInstalledNote(
            text: texts.format(
                ProductKeys.notInstalled,
                ["platform_name": texts.text("platform." + controller.platform)]
            )
        )
        .accessibilityIdentifier("purchase.notInstalled")
    }

    private func barRow(
        _ product: [String: Any], mapping: ProductCardMapping, state: BuyButtonState, copyTpwd: Bool
    ) -> some View {
        let buy = buyButton(product, mapping: mapping, state: state, copyTpwd: copyTpwd)
            .accessibilityFocused($buyFocused)
            .accessibilityIdentifier("product.buy")
            .couliProbe("product.buy", role: "hit")
        // 不在未安装、维护中或暂停转链时提供分享入口。
        let canShare = !copyTpwd && controller.snapshot.purchase.allowsBuy && config.canShare(product)
        let onShare = canShare ? config.onShare : nil
        return Group {
            if let onShare {
                ProductBottomBarLayout {
                    ProductShareSegment(title: texts.text(ProductKeys.share)) { onShare(product) }
                        .accessibilityIdentifier("product.share")
                    buy
                }
            } else {
                buy
            }
        }
    }
}

extension ProductDetailScreen {
    /// 保存原购买入口，口令复制也经重新核价和已授权的跳转步骤执行。
    @ViewBuilder
    func buyButton(
        _ product: [String: Any], mapping: ProductCardMapping, state: BuyButtonState, copyTpwd: Bool
    ) -> some View {
        let tap = {
            if controller.buyIntent() {
                config.onBuyIntent(product)
            }
        }
        if copyTpwd {
            CouliButton(
                texts.text(ProductKeys.copyTpwd),
                fillsWidth: true,
                labelProbeID: "product.buy.label",
                action: tap
            )
        } else {
            BuyButton(
                base: mapping.data.buyBase, rebate: mapping.data.rebate, context: .detail, state: state, size: .regular,
                fillsWidth: true, labelProbeID: "product.buy.label", action: tap
            )
        }
    }
}

/// 大屏（最小宽度 ≥ 600pt，03 §10.4）：详情内容限宽并水平居中。
enum ProductLayout {
    static let maxContentWidth: CGFloat = 600
}

/// 订阅购买执行器的底栏：超时条（ProductBuyTimeout：「网络不稳定，请重试」+【重试】，沿用原键）在底栏上方；底栏按购买状态渲染。
struct ProductPurchaseBar<Bar: View>: View {
    @ObservedObject var purchase: OpenPurchaseController
    let texts: SearchTexts
    let buyFocus: AccessibilityFocusState<Bool>.Binding
    @ViewBuilder let bar: (PurchaseState) -> Bar

    var body: some View {
        VStack(spacing: 0) {
            if purchase.state.phase == .timeout {
                // 渲染时捕获这次超时的编号（r3g NEW-02），旧回调重放不了之后的超时
                let ticket = purchase.state.loadingTicket
                RetryBanner(
                    message: texts.text(ProductKeys.buyTimeout),
                    retryTitle: texts.text(ProductKeys.retry),
                    isEnabled: !purchase.state.rateLimited
                ) {
                    purchase.retryAfterTimeout(ticket)
                }
                .padding(.horizontal, CouliSpacing.s4)
                .padding(.bottom, CouliSpacing.s2)
                .accessibilityIdentifier("product.buyTimeout")
            }
            bar(purchase.state)
        }
        .onChange(of: purchase.state.dialog == nil) { closed in
            // 弹层关闭（取消、授权取消、确认后）：焦点回到底栏购买按钮（A11yFocusAuthSheet；DS 弹层关闭动画后再移）
            guard closed else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard purchase.state.dialog == nil, purchase.state.phase == .idle else { return }
                buyFocus.wrappedValue = true
            }
        }
    }
}

import DesignSystem
import ProductSearch
import SwiftUI
import Trade

/// APP-13b，LinkLanding-v2 / LinkLandingOwner-v2。落地页不提供收藏、分享或改成本人购买的入口。
public struct LinkLandingContent: View {
    private let page: LinkLanding
    private let texts: SearchTexts
    private let status: PlatformPurchase
    @ObservedObject private var purchase: OpenPurchaseController
    @AccessibilityFocusState private var buyFocus: Bool
    private let buy: (String) -> Void

    public init(
        page: LinkLanding, texts: SearchTexts, status: PlatformPurchase, purchase: OpenPurchaseController,
        buy: @escaping (String) -> Void
    ) {
        self.page = page
        self.texts = texts
        self.status = status
        self.purchase = purchase
        self.buy = buy
    }

    private var price: PriceTagContent? {
        ProductCardMapper.linkPrice(page.card)
    }

    private var platform: String {
        texts.text(ProductCardKeys.platform(page.platform))
    }

    public var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                    if page.viewerIsSharer {
                        Text(verbatim: texts.text("link_landing.owner_hint"))
                            .couliFont(.footnote)
                            .foregroundColor(CouliColor.brandEmphasis)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("link.owner")
                    }
                    picture
                    summary
                    if let price {
                        disclaimer(price)
                    }
                }
                .frame(maxWidth: ProductLayout.maxContentWidth, alignment: .leading)
                .padding(.horizontal, CouliSpacing.s4)
                .padding(.top, CouliSpacing.s2)
                .padding(.bottom, CouliSpacing.s4)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ProductPurchaseBar(purchase: purchase, texts: texts, buyFocus: $buyFocus) { state in
                    ProductBottomBarShell { button(state) }
                }
            }
            .environment(\.productSafeAreaBottom, proxy.safeAreaInsets.bottom)
        }
        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
    }

    private var picture: some View {
        ZStack {
            CouliColor.backgroundSurface
            Image(systemName: "photo")
                .font(.largeTitle)
                .foregroundColor(CouliColor.textSecondary)
            ProductRemoteImage(url: ProductImageSource.url(page.card["image"]), contentMode: .fit)
        }
        .frame(maxWidth: .infinity)
        .frame(height: CouliPendingTokenMetric.linkHeroHeight)
        .clipShape(RoundedRectangle(cornerRadius: CouliRadius.card))
        .overlay {
            RoundedRectangle(cornerRadius: CouliRadius.card).strokeBorder(
                CouliColor.borderSubtle, lineWidth: CouliComponentMetric.controlBorderWidth
            )
        }
        .accessibilityHidden(true)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            HStack(spacing: CouliSpacing.s1) {
                PlatformIcon(platformCode: page.platform)
                Text(verbatim: platform).couliFont(.footnote, weight: .couliSemibold)
                if let ad = page.card["ad_label"] as? String, !ad.isEmpty {
                    CouliTag(ad, style: .outline)
                }
                if let tag = price?.presaleLabel {
                    CouliTag(tag)
                }
            }
            if let title = page.card["title"] as? String, !title.isEmpty {
                Text(verbatim: title)
                    .couliFont(.body, weight: .couliSemibold)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("link.title")
            }
            if let price {
                PriceTag(price, size: .large)
                PriceSubLine(price)
                quoted
            } else {
                Text(verbatim: texts.text(ProductCardKeys.priceUnavailable))
                    .couliFont(.body)
                    .foregroundColor(CouliColor.textSecondary)
            }
        }
        .foregroundColor(CouliColor.textPrimary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(CouliSpacing.s4)
        .couliCard()
    }

    private var quoted: some View {
        TimelineView(.everyMinute) { time in
            if let stamp = CouliFormat.linkQuote(page.card["quoted_at"] as? String,
                                                 nowMillis: Int64(time.date.timeIntervalSince1970 * 1000)) {
                Text(verbatim: texts.format("link_landing.quoted_at", ["time": stamp]))
                    .couliFont(.caption, monospacedDigits: true)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("link.quoted")
            }
        }
    }

    private func disclaimer(_ price: PriceTagContent) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            Text(verbatim: texts
                .text(price.noCoupon || price.mainLabel.isEmpty ? "price_basis.general" : "price_basis"))
            if price.presaleLabel != nil {
                Text(verbatim: PriceTerms.presalePriceNote)
            }
        }
        .couliFont(.caption)
        .foregroundColor(CouliColor.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, CouliSpacing.s1)
    }

    private func button(_ state: PurchaseState) -> some View {
        let enabled = status.allowsBuy && price != nil && !state.rateLimited
        let current = page.linkID
        return CouliButton(buttonTitle(state), isLoading: state.phase == .loading,
                           isEnabled: enabled && purchase.canTap, fillsWidth: true) {
            buy(current)
        }
        .accessibilityIdentifier("link.buy")
        .accessibilityFocused($buyFocus)
    }

    private func buttonTitle(_ state: PurchaseState) -> String {
        if status == .notLaunched {
            return texts.format(ProductCardKeys.platformComingSoon, ["platform_name": platform])
        }
        if status == .maintenance || price == nil {
            return texts.text(ProductCardKeys.retryLater)
        }
        if state.notInstalled {
            return state.notInstalledTpwd ? texts.text(ProductKeys.copyTpwd)
                : texts.format("link_landing.install", ["platform_name": platform])
        }
        return texts.text(ProductCardKeys.buyFallback)
    }
}

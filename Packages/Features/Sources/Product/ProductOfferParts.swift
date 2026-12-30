import DesignSystem
import ProductSearch
import SwiftUI
import Trade

/// 在词与金额之间、区间两端之间换行。沿用详情原有的辅助字号退档顺序，仍放不下时提供框内横滑。
struct ProductOfferMoney: View {
    let value: String
    let style: CouliTextStyle
    let probe: String

    private var text: some View {
        ProductDetailAmount(text: value, style: style, weight: style == .display ? .couliBold : .couliSemibold,
                            probeID: probe)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            text
            text.dynamicTypeSize(...DynamicTypeSize.accessibility1)
            text.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            text.dynamicTypeSize(...DynamicTypeSize.large)
            CouliDigitsScroller(probe: probe) { text }
        }
    }
}

struct ProductOfferRebate: View {
    let content: RebateTagContent
    let note: String?

    var spoken: String {
        content.accessibilityText + (note.map { PriceTerms.spokenPause + $0 } ?? "")
    }

    var body: some View {
        let accent = content.usesRebateAccent
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s1, verticalSpacing: 0) {
                HStack(spacing: CouliSpacing.s1) {
                    if accent {
                        CouliIconView(.clock, size: CouliComponentMetric.iconInline, relativeTo: .footnote)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: content.label ?? content.text)
                        .couliFont(.footnote, weight: .couliMedium)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !content.amountParts.isEmpty {
                    CouliFlowLayout(horizontalSpacing: 0, verticalSpacing: 0) {
                        ForEach(Array(content.amountParts.enumerated()), id: \.offset) { index, part in
                            ProductOfferMoney(value: part, style: .body,
                                              probe: index == 0 ? "product.amount.rebate.min" :
                                                  "product.amount.rebate.max")
                        }
                    }
                }
            }
            .foregroundStyle(accent ? CouliColor.rebateText : CouliColor.textSecondary)
            .padding(.horizontal, CouliSpacing.s2)
            .padding(.vertical, CouliSpacing.s1)
            .background(accent ? CouliColor.rebateBackground : CouliColor.backgroundMuted,
                        in: RoundedRectangle(cornerRadius: CouliRadius.button))
            .couliProbe("product.rebateTag", role: "tag")
            if let note {
                Text(verbatim: note)
                    .couliFont(.caption)
                    .foregroundStyle(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }
}

struct ProductShopEntry: View {
    let shop: ProductOffer.Shop
    @ObservedObject var entry: ProductShopController
    let texts: SearchTexts

    var body: some View {
        Button(action: entry.open) {
            ProductOfferShop(shop: shop, actionLabel: texts.text("shop.enter"))
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityLabel(Text(verbatim: ([shop.entryDescription] + shop.scores)
                .joined(separator: PriceTerms.spokenPause)))
        .accessibilityIdentifier("product.shop.enter")
        .disabled(entry.state.blocksPurchase || entry.state.rateLimited)
    }
}

/// 只有店铺资料时展示只读卡片，无进店执行器时不提供不可用按钮。
struct ProductOfferShop: View {
    let shop: ProductOffer.Shop
    var actionLabel: String?

    var body: some View {
        HStack(alignment: .top, spacing: CouliSpacing.s3) {
            logo
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                Text(verbatim: shop.name)
                    .couliFont(.body, weight: .couliSemibold)
                    .foregroundStyle(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if !shop.scores.isEmpty {
                    CouliFlowLayout(horizontalSpacing: CouliSpacing.s3, verticalSpacing: CouliSpacing.s1) {
                        ForEach(Array(shop.scores.enumerated()), id: \.offset) { _, score in
                            Text(verbatim: score)
                                .couliFont(.footnote)
                                .foregroundStyle(CouliColor.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if let actionLabel {
                Spacer(minLength: 0)
                HStack(spacing: CouliSpacing.s1) {
                    Text(verbatim: actionLabel)
                        .couliFont(.footnote, weight: .couliSemibold)
                        .fixedSize(horizontal: false, vertical: true)
                    CouliIconView(.chevron, size: CouliComponentMetric.iconInline)
                }
                .foregroundStyle(CouliColor.textSecondary)
            }
        }
        .couliCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: ([shop.description] + shop.scores)
                .joined(separator: PriceTerms.spokenPause)))
        .accessibilityIdentifier("product.shop")
        .couliProbe("product.shop", role: "text", text: shop.name)
    }

    @ViewBuilder private var logo: some View {
        if let url = shop.logo {
            let size = PlatformIconSize.sheet.points
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                } else {
                    defaultIcon
                }
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
        } else {
            defaultIcon
        }
    }

    @ViewBuilder private var defaultIcon: some View {
        if PlatformIcon.hasBuiltinImage(shop.platform) {
            PlatformIcon(platformCode: shop.platform, size: .sheet)
        } else {
            Image(systemName: "bag")
                .font(.title2)
                .foregroundStyle(CouliColor.textSecondary)
                .accessibilityHidden(true)
        }
    }
}

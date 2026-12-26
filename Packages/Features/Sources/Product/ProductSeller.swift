import DesignSystem
import ProductSearch
import SwiftUI
import Trade

/// 详情的店铺只消费接口字段。天猫在视觉上单独标明，进店的授权、安装状态仍按淘宝处理。
struct ProductSeller: View {
    let shop: ProductShop
    let brand: String
    let texts: SearchTexts
    let purchase: OpenPurchaseController?
    @Environment(\.dynamicTypeSize) private var textSize

    static func brand(_ product: TradeObject) -> String {
        let platform = product["platform"] as? String ?? ""
        return platform == "taobao" && product["shop_type"] as? String == "tmall" ? "tmall" : platform
    }

    static func badge(_ data: ProductCardData, product: TradeObject, texts: SearchTexts) -> ProductCardData {
        guard brand(product) == "tmall" else { return data }
        var result = data
        result.platformName = texts.text("platform.tag.tmall")
        result.platformCode = "tmall"
        return result
    }

    static func sales(_ product: TradeObject, texts: SearchTexts) -> String? {
        guard product["platform"] as? String == "pdd", let value = product["sales_text"] as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return texts.format("rank.sales.neutral", ["sales": value])
    }

    var body: some View {
        if let entry = shop.entry, let purchase {
            Button {
                purchase.enterShop(entry)
            } label: {
                block(enter: true)
            }
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.card))
            .accessibilityLabel(Text(verbatim: spoken(enter: true)))
            .accessibilityIdentifier("product.shop.enter")
        } else {
            block(enter: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: spoken(enter: false)))
                .accessibilityIdentifier("product.shop")
        }
    }

    private func score(_ item: ProductShop.Score) -> String {
        texts.text("shop.score." + item.key) + " " + item.value
    }

    private func spoken(enter: Bool) -> String {
        let label = texts.format(enter ? "shop.a11y.enter" : "shop.a11y", [
            "platform_name": texts.text("platform.tag." + brand), "shop_name": shop.name,
        ])
        return ([label] + shop.scores.map(score)).joined(separator: PriceTerms.spokenPause)
    }

    private func block(enter: Bool) -> some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: CouliSpacing.s2))
            : AnyLayout(HStackLayout(spacing: CouliSpacing.s3))
        return layout {
            logo
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                Text(verbatim: shop.name)
                    .couliFont(.body, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if !shop.scores.isEmpty {
                    CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                        ForEach(shop.scores, id: \.key) { item in
                            Text(verbatim: score(item))
                                .couliFont(.caption)
                                .foregroundColor(CouliColor.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if enter {
                HStack(spacing: CouliSpacing.s1) {
                    Text(verbatim: texts.text("shop.enter")).couliFont(.body, weight: .couliSemibold)
                    Image(systemName: "chevron.right").couliFont(.caption)
                }
                .fixedSize()
                .foregroundColor(CouliColor.brandEmphasis)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(CouliSpacing.s4)
        .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous)
            .fill(CouliColor.backgroundSurface))
        .contentShape(Rectangle())
    }

    private var logo: some View {
        Group {
            if let url = shop.logo {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit()
                    } else {
                        fallback
                    }
                }
            } else {
                fallback
            }
        }
        .frame(width: PlatformIconSize.grid.points, height: PlatformIconSize.grid.points)
        .clipShape(RoundedRectangle(cornerRadius: CouliRadius.small))
        .accessibilityHidden(true)
    }

    @ViewBuilder private var fallback: some View {
        if PlatformIcon.hasBuiltinImage(brand) {
            PlatformIcon(platformCode: brand, size: .grid)
        } else {
            Image(systemName: "building.2")
                .resizable().scaledToFit()
                .padding(CouliSpacing.s2)
                .foregroundColor(CouliColor.textSecondary)
                .background(CouliColor.backgroundMuted)
        }
    }
}

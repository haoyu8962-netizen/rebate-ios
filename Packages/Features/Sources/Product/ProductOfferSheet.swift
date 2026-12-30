import DesignSystem
import ProductSearch
import SwiftUI

/// 同一商品的优惠和返利依据分别呈现。弹层只读，核价仍从页面底部购买按钮发起。
struct ProductOfferSheet: View {
    enum Kind: String, Identifiable {
        case coupon, rebate

        var id: Self {
            self
        }

        var identifier: String {
            self == .coupon ? "product.couponSheet" : "product.disclaimer"
        }
    }

    let kind: Kind
    let offer: ProductOffer
    let texts: SearchTexts
    @Environment(\.dismiss) private var dismiss
    @AccessibilityFocusState private var titleFocused: Bool

    private var title: String {
        texts.text(kind == .coupon ? "coupon.detail.title" : "card.disclaimer_title")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CouliSpacing.s4) {
                Text(verbatim: title)
                    .couliFont(.title, weight: .couliSemibold)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                    .accessibilityIdentifier(kind.identifier + ".title")
                switch kind {
                case .coupon:
                    if let coupon = offer.coupon {
                        details(coupon)
                    }
                case .rebate:
                    disclosure
                }
                Button {
                    dismiss()
                } label: {
                    Text(verbatim: texts.text("card.disclaimer_close"))
                        .couliFont(.body, weight: .couliSemibold)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
                }
                .buttonStyle(.bordered)
                .tint(CouliColor.brandEmphasis)
                .accessibilityIdentifier(kind.identifier + ".close")
            }
            .frame(maxWidth: ProductLayout.maxContentWidth, alignment: .leading)
            .padding(CouliSpacing.s5)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(CouliColor.textPrimary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(kind.identifier)
        .couliProbe(kind.identifier, role: "sheet")
        .onAppear { titleFocused = true }
    }

    @ViewBuilder private func details(_ coupon: ProductOffer.Coupon) -> some View {
        let before = texts.text(coupon.isPdd ? "coupon.detail.pre_coupon.pdd" : "coupon.detail.pre_coupon")
        let after = texts.text(coupon.isPdd ? "coupon.detail.final.pdd" : "coupon.detail.final")
        line(before, fen: coupon.before, probe: "product.amount.before")
        line(texts.text("coupon.detail.coupon"), fen: -coupon.discount, probe: "product.amount.coupon")
        Divider()
        line(after, fen: coupon.final, probe: "product.amount.final", emphasized: true)
        BadgedTitle(platform: offer.platformTitle, platformCode: offer.platform, title: offer.data.title,
                    style: .footnote, weight: .couliSemibold, lineLimit: nil, solidBadge: true)
        if let expires = coupon.expires {
            note(expires)
                .accessibilityIdentifier("product.coupon.expires")
        }
        let terms = coupon.isPdd ? texts.text("coupon.detail.terms.pdd")
            : texts.format("coupon.detail.terms", ["platform_name": offer.data.platformName])
        if !terms.isEmpty {
            note(terms)
        }
    }

    private func line(_ label: String, fen: Int64, probe: String, emphasized: Bool = false) -> some View {
        let amount = CouliFormat.money(fen: fen)
        return valueRow(label, value: amount, probe: probe,
                        spoken: label + PriceTerms.spokenPause + CouliFormat.moneySpoken(fen: fen),
                        emphasized: emphasized)
    }

    private func valueRow(_ label: String, value: String, probe: String, spoken: String,
                          emphasized: Bool = false) -> some View {
        let heading = Text(verbatim: label)
            .couliFont(.body, weight: emphasized ? .couliSemibold : .regular)
            .fixedSize(horizontal: false, vertical: true)
        let price = ProductOfferMoney(value: value, style: emphasized ? .title : .body, probe: probe)
            .foregroundStyle(emphasized ? CouliColor.priceText : CouliColor.textPrimary)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s3) {
                heading.fixedSize()
                Spacer(minLength: 0)
                price.fixedSize()
            }
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                heading
                price
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }

    private var disclosure: some View {
        ForEach(Array(offer.disclosure.enumerated()), id: \.offset) { _, line in
            note(line)
        }
    }

    private func note(_ line: String) -> some View {
        Text(verbatim: line)
            .couliFont(.body)
            .foregroundStyle(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

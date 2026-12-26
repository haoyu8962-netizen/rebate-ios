import DesignSystem
import ProductSearch
import SwiftUI

struct ProductCouponEntry: View {
    let coupon: ProductCoupon
    let data: ProductCardData
    let texts: SearchTexts
    @State private var showing = false
    @AccessibilityFocusState private var focused: Bool

    private func title(_ amount: String) -> String {
        let tag = texts.format("coupon.tag", ["amount": amount])
        guard let end = coupon.expires else { return tag }
        return tag + PriceTerms.separator + texts.format("coupon.valid_until", ["end_at": end])
    }

    var body: some View {
        Button {
            showing = true
        } label: {
            HStack(spacing: CouliSpacing.s1) {
                Text(verbatim: title(CouliFormat.money(fen: coupon.discount)))
                    .couliFont(.footnote, weight: .couliMedium, monospacedDigits: true)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                CouliIconView(.chevron, size: CouliComponentMetric.iconInline, relativeTo: .footnote)
            }
            .foregroundColor(CouliColor.rebateText)
            .padding(.horizontal, CouliSpacing.s2)
            .padding(.vertical, CouliSpacing.s1)
            .background(CouliColor.rebateBackground, in: RoundedRectangle(cornerRadius: CouliRadius.small))
            .frame(minHeight: CouliHitTarget.minimum)
            .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityLabel(Text(verbatim: title(CouliFormat.moneySpoken(fen: coupon.discount))
                + PriceTerms.spokenPause + texts.text("coupon.detail.title")))
        .accessibilityIdentifier("product.coupon")
        .accessibilityFocused($focused)
        .couliProbe("product.coupon", role: "hit", text: title(CouliFormat.money(fen: coupon.discount)))
        .onChange(of: coupon) { _ in showing = false }
        .sheet(isPresented: $showing, onDismiss: { focused = true }, content: {
            ProductCouponPanel(coupon: coupon, data: data, texts: texts)
        })
    }
}

private struct ProductCouponPanel: View {
    let coupon: ProductCoupon
    let data: ProductCardData
    let texts: SearchTexts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        CouliSheet(
            title: texts.text("coupon.detail.title"), closeLabel: texts.text("feedback.close"),
            closeID: "coupon.close", alwaysScrollBody: true, onClose: dismiss.callAsFunction
        ) {
            VStack(alignment: .leading, spacing: CouliSpacing.s4) {
                row("pre_coupon", coupon.before)
                row("coupon", -coupon.discount)
                Divider()
                row("final", coupon.after)
                terms
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("coupon.details")
        } actions: {
            CouliButton(texts.text("card.disclaimer_close"), kind: .secondary, fillsWidth: true) { dismiss() }
                .accessibilityIdentifier("coupon.done")
        }
        .presentationDetents(size.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.hidden)
    }

    private func row(_ kind: String, _ amount: Int64) -> some View {
        let suffix = coupon.pdd && kind != "coupon" ? ".pdd" : ""
        let name = texts.text("coupon.detail." + kind + suffix)
        return ProductCouponLine(name: name, amount: amount, key: kind)
    }

    private var terms: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            Text(verbatim: data.platformName + " " + data.title)
                .foregroundColor(CouliColor.textPrimary)
            if let end = coupon.expires {
                Text(verbatim: texts.format("coupon.detail.until", ["end_at": end]))
                    .accessibilityIdentifier("coupon.expiry")
            }
            if coupon.pdd {
                Text(verbatim: texts.text("coupon.detail.verify.pdd"))
            } else if !data.platformName.isEmpty {
                Text(verbatim: texts.format(
                    "coupon.detail.verify",
                    ["platform_name": data.purchasePlatformName(texts: texts.text)]
                ))
            }
        }
        .couliFont(.footnote)
        .foregroundColor(CouliColor.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ProductInfoPanel: View {
    let lines: [DisclaimerFooter.Line]
    let texts: SearchTexts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        CouliSheet(
            title: texts.text("card.disclaimer_title"), closeLabel: texts.text("feedback.close"),
            closeID: "product.info.close", alwaysScrollBody: true, onClose: dismiss.callAsFunction
        ) {
            ProductDetailDisclaimer(lines: lines)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("product.disclaimer")
        } actions: {
            CouliButton(texts.text("card.disclaimer_close"), kind: .secondary, fillsWidth: true) { dismiss() }
                .accessibilityIdentifier("product.info.done")
        }
        .presentationDetents(size.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.hidden)
    }
}

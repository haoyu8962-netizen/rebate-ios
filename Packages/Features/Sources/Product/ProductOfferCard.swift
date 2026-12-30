import DesignSystem
import ProductSearch
import SwiftUI

/// 报价卡只显示一个商品主价。券与估算依据是两种只读解释，均不触发购买。
struct ProductOfferCard: View {
    let offer: ProductOffer
    let texts: SearchTexts
    let onAskAI: (() -> Void)?
    let onContact: (() -> Void)?
    let onPresent: (Bool) -> Void
    let rebateOverride: AnyView?
    @State private var sheet: ProductOfferSheet.Kind?
    @State private var returnTo: ProductOfferSheet.Kind?
    @AccessibilityFocusState private var focused: ProductOfferSheet.Kind?
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var data: ProductCardData {
        offer.data
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            if offer.hasPrice {
                priceAndCoupon
                qualifiers
            }
            if let unavailable = data.priceUnavailableText {
                Text(verbatim: unavailable)
                    .couliFont(.body, weight: .couliSemibold)
                    .fixedSize(horizontal: false, vertical: true)
            }
            rebate
            heading
            if onAskAI != nil || onContact != nil {
                CouliFlowLayout(horizontalSpacing: CouliSpacing.s5, verticalSpacing: CouliSpacing.s1) {
                    if let onAskAI {
                        tool(.chat, title: texts.text(ProductKeys.askAI), id: "product.askAI", action: onAskAI)
                    }
                    if let onContact {
                        tool(.user, title: texts.text("product.contact"), id: "product.contact", action: onContact)
                    }
                }
            }
        }
        .foregroundStyle(CouliColor.textPrimary)
        .couliCard()
        .couliProbe("product.card", role: "card")
        .sheet(item: $sheet, onDismiss: {
            onPresent(false)
            focused = returnTo
            returnTo = nil
        }, content: { kind in
            ProductOfferSheet(kind: kind, offer: offer, texts: texts)
                .presentationDetents(dynamicType.isAccessibilitySize ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
        })
        // 打开后报价或平台能力改变，不让旧弹层继续展示先前的数据。
        .onChange(of: offer.coupon) { _ in sheet = nil }
        .onChange(of: offer.disclosure) { _ in sheet = nil }
        .onChange(of: data.rebate) { _ in sheet = nil }
    }

    private func present(_ kind: ProductOfferSheet.Kind) {
        onPresent(true)
        returnTo = kind
        focused = nil
        sheet = kind
    }

    private var priceAndCoupon: some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s3, verticalSpacing: CouliSpacing.s1) {
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s1, verticalSpacing: 0) {
                if !data.price.mainLabel.isEmpty {
                    Text(verbatim: data.price.mainLabel)
                        .couliFont(.footnote)
                        .foregroundStyle(CouliColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ProductOfferMoney(value: data.price.mainAmount, style: .display, probe: "product.amount.price")
                    .foregroundStyle(CouliColor.priceText)
                if !offer.priceSuffix.isEmpty {
                    Text(verbatim: offer.priceSuffix).couliFont(.footnote)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: data.price.mainAccessibilityText + offer.priceSuffix))
            if let coupon = offer.coupon {
                couponButton(coupon)
            }
        }
    }

    private func couponButton(_ coupon: ProductOffer.Coupon) -> some View {
        let label = texts.format("coupon.tag", ["amount": CouliFormat.money(fen: coupon.discount)])
        let spoken = texts.format("coupon.tag", ["amount": CouliFormat.moneySpoken(fen: coupon.discount)])
        return Button {
            present(.coupon)
        } label: {
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s1, verticalSpacing: CouliSpacing.s1) {
                ProductOfferMoney(value: label, style: .footnote, probe: "product.coupon.tag")
                if let expires = coupon.expires {
                    Text(verbatim: PriceTerms.separator + expires)
                        .couliFont(.caption, monospacedDigits: true)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(CouliColor.brandEmphasis)
            .padding(.horizontal, CouliSpacing.s2)
            .padding(.vertical, CouliSpacing.s1)
            .background(CouliColor.brandSubtle, in: RoundedRectangle(cornerRadius: CouliRadius.tag))
            .couliHitTarget()
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityLabel(Text(verbatim: [spoken, coupon.expires, texts.text("coupon.detail.title")]
                .compactMap(\.self).joined(separator: PriceTerms.spokenPause)))
        .accessibilityFocused($focused, equals: .coupon)
        .accessibilityIdentifier("product.coupon")
        .couliProbe("product.coupon", role: "hit")
    }

    @ViewBuilder private var qualifiers: some View {
        if let presale = data.price.presaleLabel {
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                CouliTag(presale)
                note(PriceTerms.presalePriceNote)
            }
        }
        if let spec = offer.specNote {
            note(spec).accessibilityIdentifier("product.specNote")
                .couliProbe("product.specNote", role: "text", text: spec)
        }
        if let jdPlus = offer.jdPlus {
            note(jdPlus).accessibilityIdentifier("product.jdPlusNote")
                .couliProbe("product.jdPlusNote", role: "text", text: jdPlus)
        }
        if !offer.notes.isEmpty {
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                ForEach(Array(offer.notes.enumerated()), id: \.offset) { _, label in
                    CouliTag(label)
                }
            }
            .couliProbe("product.benefitTags", role: "tags")
        }
        if let stale = offer.stale {
            note(stale)
                .accessibilityIdentifier("product.fetchedAt")
                .couliProbe("product.fetchedAt", role: "text", text: stale)
        }
    }

    @ViewBuilder private var rebate: some View {
        if let rebateOverride {
            // 原因按钮保持 44 点热区，视觉行高 32 点。给外扩的命中区域留出上下空间。
            rebateOverride.padding(.vertical, CouliSpacing.s2)
        } else if data.priceUnavailableText == nil, !data.rebateNotLaunched {
            let content = data.rebate.hidingAmount(data.amountHidden)
            let label = ProductOfferRebate(content: content,
                                           note: data.rebate.kind == .range && !data.amountHidden
                                               ? data.settlementNote : nil)
            if !offer.disclosure.isEmpty {
                Button {
                    present(.rebate)
                } label: {
                    CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                        label
                        Image(systemName: "info.circle")
                            .font(.body)
                            .foregroundStyle(CouliColor.textSecondary)
                            .accessibilityHidden(true)
                    }
                    .couliHitTarget()
                }
                .buttonStyle(CouliPlainButtonStyle())
                .accessibilityLabel(Text(verbatim: label.spoken + PriceTerms.spokenPause + data.disclaimerButtonLabel))
                .accessibilityFocused($focused, equals: .rebate)
                .accessibilityIdentifier("product.rebateInfo")
                .couliProbe("product.rebateInfo", role: "hit")
            } else {
                label
            }
        }
    }

    @ViewBuilder private var heading: some View {
        BadgedTitle(platform: offer.platformTitle, platformCode: offer.platform,
                    title: data.title, style: .body, weight: .couliSemibold,
                    lineLimit: dynamicType.isAccessibilitySize ? nil : 2, solidBadge: true, isHeader: true)
            .accessibilityIdentifier("product.title")
            .couliProbe("product.title", role: "title")
        if let sales = offer.sales {
            note(sales).accessibilityIdentifier("product.sales")
                .couliProbe("product.sales", role: "text", text: sales)
        }
    }

    private func note(_ title: String) -> some View {
        Text(verbatim: title)
            .couliFont(.footnote)
            .foregroundStyle(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func tool(_ icon: CouliIcon, title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: CouliSpacing.s1) {
                CouliIconView(icon, size: CouliComponentMetric.iconInline)
                    .couliProbe(id + ".icon", role: "icon")
                Text(verbatim: title)
                    .couliFont(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .couliTextNaturalProbe(id + ".label", role: "text", text: title, style: .footnote)
            }
            .foregroundStyle(CouliColor.textSecondary)
            .couliHitTarget()
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityIdentifier(id)
        .couliProbe(id, role: "hit")
    }
}

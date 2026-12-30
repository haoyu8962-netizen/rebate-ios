import SwiftUI

/// 优惠明细与主卡共用整段金额排版，行名放不下时与金额分行。
public struct ProductCouponLine: View {
    private let name: String
    private let amount: Int64
    private let key: String
    @State private var room: CGFloat?

    public init(name: String, amount: Int64, key: String) {
        self.name = name
        self.amount = amount
        self.key = key
    }

    public var body: some View {
        let label = Text(verbatim: name)
            .couliFont(.body, weight: key == "final" ? .couliSemibold : .regular)
            .foregroundColor(CouliColor.textPrimary)
        let amountText = CouliFormat.money(fen: amount)
        let value = ProductDetailAmount(text: amountText, style: .body, weight: .couliSemibold,
                                        probeID: "product.coupon.amount." + key)
            .foregroundColor(key == "final" ? CouliColor.priceText : CouliColor.textPrimary)
        ViewThatFits(in: .horizontal) {
            HStack {
                label.fixedSize()
                Spacer(minLength: CouliSpacing.s2)
                value.fixedSize()
            }
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                label
                value
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .environment(\.productAmountWidth, room)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            GeometryReader { proxy in
                Color.clear.onAppear { room = proxy.size.width }
                    .onChange(of: proxy.size.width) { room = $0 }
            }
        }
        .couliProbe("product.coupon.row." + key, role: "row", text: name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name + PriceTerms.spokenPause + CouliFormat.moneySpoken(fen: amount)))
        .accessibilityIdentifier("coupon." + key)
    }
}

import Generated
import SwiftUI

/// 第 4 批由搜索结果、同页推荐和查返利显式使用。商品动作、价格和返利仍来自同一份映射。
public struct SearchCardPresentation: Sendable {
    let grid: Bool
    let readOnly: Bool
    let actionTitle: String
    let actionLabel: String
    let usesAmountButton: Bool
    let coupon: String?
    let tags: [ProductCardTag]
    let lines: [(text: String, spoken: String)]
    public let summary: String

    @MainActor public init(
        _ data: ProductCardData,
        item: [String: Any],
        grid: Bool,
        texts: (String) -> String,
        readOnly: Bool = false
    ) {
        self.readOnly = readOnly
        self.grid = grid
        let action = Self.action(data, item: item, texts: texts)
        actionTitle = action.title
        actionLabel = action.label
        usesAmountButton = action.compact && !readOnly

        var parts = [BadgedTitle.accessibilityText(platform: data.platformName, title: data.title)]
        let fen = ProductCardMapper.int64(item["coupon_fen"]) ?? 0
        let hasCoupon = !data.hidesPrice && data.price.subLine != nil && fen > 0
        tags = data.allTags.filter { !hasCoupon || $0.text != PriceTerms.hasCoupon }
        parts += tags.map(\.text)
        if !data.hidesPrice {
            parts.append(data.price.mainAccessibilityText)
        }
        if hasCoupon {
            coupon = CouliFormat.money(fen: fen) + " " + PriceTerms.coupon
            parts.append(CouliFormat.moneySpoken(fen: fen) + PriceTerms.coupon)
        } else {
            coupon = nil
        }
        if data.showsRebate, !usesAmountButton {
            parts.append(data.rebate.hidingAmount(data.amountHidden).accessibilityText)
        }
        var notes = [data.priceUnavailableText].compactMap(\.self) + data.notes
        if !data.hidesPrice, data.price.presaleLabel != nil {
            notes.append(PriceTerms.presalePriceNote)
        }
        lines = notes.map { ($0, $0) }
        parts += notes
        summary = parts.filter { !$0.isEmpty }.joined(separator: PriceTerms.spokenPause)
    }

    private struct Action {
        let title: String
        let label: String
        let compact: Bool

        init(_ title: String, label: String? = nil) {
            self.title = title
            self.label = label ?? title
            compact = label != nil
        }
    }

    private static func action(
        _ data: ProductCardData, item: [String: Any], texts: (String) -> String
    ) -> Action {
        let key = (item["cta"] as? [String: Any])?["text_key"] as? String
        guard data.rebate.kind == .amount, let amount = data.rebate.singleAmount else {
            return Action(data.buyBase)
        }
        // 遮罩、临时覆盖与不可用时不能直接使用已经填了金额的 buyBase。
        let fallback = ProductCardMapper.ctaText(ProductCardKeys.buyFallback, rebate: data.rebate,
                                                 texts: texts, onFallback: { _ in })
        let verb = fallback.isEmpty || fallback.contains(amount) ? DefaultTexts
            .text(ProductCardKeys.buyFallback) ?? "" : fallback
        guard key == "btn.buy.rebate", data.buyState == .normal, data.showsRebate,
              !data.amountHidden, !data.hidesPrice,
              item["rebate_basis"] as? String == "normal", item["availability"] as? String != "off_shelf",
              !ProductCardMapper.pricePending(item), item[ProductCardMapper.provisionalRebateKey] as? Bool != true,
              let min = ProductCardMapper.int64(item["rebate_min_fen"]), min > 0,
              min == ProductCardMapper.int64(item["rebate_max_fen"]), amount == CouliFormat.money(fen: min),
              texts("btn.buy.rebate").contains("{amount}"),
              texts("btn.buy.rebate").replacingOccurrences(of: "{amount}", with: amount) == data.buyBase
        else {
            let title = data.buyBase.contains(amount) ? verb : data.buyBase
            return Action(title)
        }
        return Action(data.rebate.text, label: verb + data.rebate.accessibilityText)
    }
}

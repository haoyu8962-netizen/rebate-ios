import DesignSystem
import Generated
import OrderCore
import SwiftUI

/// 仅适用的缺失金额显示一字线。隐藏优先于缺失，在读屏中也不可泄漏隐藏的值是否存在。
enum OrderListAmountText {
    static func display(_ cell: AmountCellView, hidden: Bool, expected: Bool = false) -> String? {
        guard expected || cell.fen != nil else { return nil }
        if hidden, cell.maskable {
            return OrderAmountCells.mask
        }
        guard let fen = cell.fen, !cell.minus || fen != Int64.min else { return "—" }
        return CouliFormat.money(fen: cell.minus ? -fen : fen)
    }

    static func spoken(_ cell: AmountCellView, hidden: Bool, expected: Bool, texts: OrderTexts) -> String? {
        guard expected else { return nil }
        if hidden, cell.maskable {
            return texts.text(OrderKeys.hiddenSpoken)
        }
        guard cell.fen != nil else { return texts.text("state.value_missing.a11y") }
        return display(cell, hidden: false)
    }
}

/// 整卡摘要。全部缺失时由独立的金额错误区负责朗读，不能把缺值或掩码重复拼入卡名。
@MainActor
enum OrderCardSpeech {
    static func label(_ item: OrderSummary, texts: OrderTexts, hidden: Bool) -> String {
        var parts: [String] = []
        let platform = texts.text("platform." + item.platform)
        if !platform.isEmpty {
            parts.append(platform)
        }
        let title = OrderTitleImage.view(item)
        if let text = title.title ?? title.titleKey.map(texts.text) {
            parts.append(text)
        }
        if let quantity = item.quantity {
            parts.append(texts.format(OrderKeys.quantity, ["n": String(quantity)]))
        }
        if let number = OrderNumberDisplay.view(item).text {
            let spoken = OrderNumberDisplay.spoken(number, star: texts.text(OrderKeys.starSpoken))
            parts.append(texts.format(OrderKeys.orderNo, ["no": spoken]))
        }
        let cells = OrderAmountCells.view(item)
        let fields = OrderAmountProjection(item, surface: .list)
        if !fields.failed {
            for (cell, applicable) in [(cells.left, fields.paid)] + (cells.right.map { [($0, fields.rebate)] } ?? []) {
                if let value = OrderListAmountText.spoken(cell, hidden: hidden, expected: applicable, texts: texts) {
                    parts.append(texts.text(cell.labelKey) + " " + value)
                }
            }
        }
        parts.append(OrderStatusLine.label(item, texts: texts, hidden: hidden))
        return parts.joined(separator: PriceTerms.spokenPause)
    }
}

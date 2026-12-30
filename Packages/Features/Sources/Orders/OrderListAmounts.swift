import DesignSystem
import Generated
import OrderCore
import SwiftUI

/// 金额格显示的字（只走 DesignSystem 的格式化，AGENTS 硬规则 3）。金额为 null 返回 nil（只显示标签）。
enum OrderListAmountText {
    static func display(_ cell: AmountCellView, hidden: Bool) -> String? {
        guard let fen = cell.fen else { return nil }
        if hidden, cell.maskable {
            return OrderAmountCells.mask
        }
        return CouliFormat.money(fen: cell.minus ? -fen : fen)
    }
}

/// 整卡读屏一项的读名（brief §4.2）：平台、商品名、件数、单号、金额（返利隐藏时读「金额已隐藏」；null 的格不读）、状态。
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
        for (cell, rebate) in [(cells.left, false)] + (cells.right.map { [($0, true)] } ?? []) {
            guard cell.fen != nil else { continue }
            let value = rebate && hidden && cell.maskable ? texts.text(OrderKeys.hiddenSpoken)
                : OrderListAmountText.display(cell, hidden: false) ?? ""
            parts.append(texts.text(cell.labelKey) + " " + value)
        }
        parts.append(OrderStatusLine.label(item, texts: texts, hidden: hidden))
        if item.isPriceCompare == true {
            parts.append(texts.text(OrderKeys.compareTag))
        }
        return parts.joined(separator: PriceTerms.spokenPause)
    }
}

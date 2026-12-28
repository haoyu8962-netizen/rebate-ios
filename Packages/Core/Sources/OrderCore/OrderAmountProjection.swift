import Foundation
import Generated

/// 金额区仅解释当前页面按状态应展示的字段。缺少、实际为零和此页没有这个字段是三种情况。
public struct OrderAmountProjection {
    public enum Surface { case list, detail }

    public let paid: Bool
    public let rebate: Bool
    public let failed: Bool

    public init(_ item: OrderSummary, surface: Surface) {
        let status = item.displayStatus
        let unpaid = status == .depositPaid || (status == .invalid && item.reason == "PRESALE_UNPAID")
        let noPaymentSlot = status == .unknown || (surface == .list && status == .noRebate)
        paid = item.payAmountFen != nil || (!unpaid && !noPaymentSlot)
        let cells = OrderAmountCells.view(item)
        let detailOnly = OrderAmountCells.credited.contains(status) || status == .clawedBack
        // G-O02 列表没有实返与扣回字段，保留其标签，不把预估收益当实返，也不从详情借入。
        rebate = cells.right != nil && (surface == .detail || !detailOnly || cells.right?.fen != nil)
        failed = (paid || rebate) && cells.left.fen == nil && cells.right?.fen == nil
    }

    /// 既有订单的归属、平台和显示状态全部匹配后，才允许从这一单的响应补金额。
    static func sameOrder(_ first: OrderSummary, _ second: OrderSummary) -> Bool {
        first.orderId == second.orderId && first.platform == second.platform &&
            first.orderNo == second.orderNo && first.maskedOrderNo == second.maskedOrderNo &&
            first.displayStatusRaw == second.displayStatusRaw && first.reason == second.reason &&
            first.isOtherProduct == second.isOtherProduct
    }

    /// 只补适用的金额。详情返回的商品、购买件数、单号、时间线等不参与局部重试。
    static func patch(_ original: OrderSummary, with response: OrderSummary, surface: Surface) -> OrderSummary? {
        guard sameOrder(original, response) else { return nil }
        var updated = original
        updated.payAmountFen = response.payAmountFen
        if OrderAmountCells.estimated.contains(original.displayStatus) {
            updated.estRebateFen = response.estRebateFen
        }
        if surface == .detail {
            if OrderAmountCells.credited.contains(original.displayStatus) {
                updated.actualFen = response.actualFen
            } else if original.displayStatus == .clawedBack {
                updated.clawbackFen = response.clawbackFen
            }
        }
        guard !OrderAmountProjection(updated, surface: surface).failed else { return nil }
        return updated
    }
}

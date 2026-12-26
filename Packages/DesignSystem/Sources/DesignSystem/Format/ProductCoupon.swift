import Foundation

/// 只读详情本次已返回的报价。部分更新、库存异常、金额未知时不能沿用原券。
public struct ProductCoupon: Equatable, Sendable {
    public let before: Int64
    public let discount: Int64
    public let after: Int64
    public let pdd: Bool
    public let expires: String?

    public init?(_ card: [String: Any], now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        guard !ProductCardMapper.priceUnavailable(card), !ProductCardMapper.pricePending(card),
              card["rebate_basis"] as? String != "amount_unknown",
              card["availability"] as? String != "off_shelf",
              let before = ProductCardMapper.int64(card["price_fen"]), before > 0,
              let discount = ProductCardMapper.int64(card["coupon_fen"]), (1...before).contains(discount),
              let after = ProductCardMapper.int64(card["final_price_fen"]), after >= 0, after <= before
        else { return nil }
        self.before = before
        self.discount = discount
        self.after = after
        pdd = card["platform"] as? String == "pdd"
        expires = Self.time(card["coupon_end_at"], now: now)
    }

    private static func time(_ raw: Any?, now: Int64) -> String? {
        guard let value = raw as? String, value.utf8.count <= 40,
              value.range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?\+08:00$"#, options: .regularExpression) != nil,
              let millis = ProductCardMapper.epochMillis(value) else { return nil }
        return CouliFormat.timeListFuture(epochMillis: millis, nowEpochMillis: now)
    }
}

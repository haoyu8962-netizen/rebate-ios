import DesignSystem
import Foundation
import XCTest

final class ProductCouponTests: XCTestCase {
    private let base: [String: Any] = [
        "platform": "pdd", "price_fen": 1534, "coupon_fen": 300, "final_price_fen": 1234, "availability": "ok",
    ]

    func testAmountsRenderedFromIntegerFieldsEvenWhenNetPriceIsPresent() throws {
        var card = base
        card["est_net_price_fen"] = 1000
        let coupon = try XCTUnwrap(ProductCoupon(card))
        XCTAssertTrue(coupon.pdd)
        XCTAssertEqual(CouliFormat.money(fen: coupon.before), "¥15.34")
        XCTAssertEqual(CouliFormat.money(fen: -coupon.discount), "-¥3")
        XCTAssertEqual(CouliFormat.money(fen: coupon.after), "¥12.34")
        XCTAssertNil(coupon.expires)
    }

    func testExpiryUsesMainlandMinuteAndCanCrossTheYear() {
        let now: Int64 = 1_790_000_000_000
        for (value, expected) in [
            ("2026-11-10T23:59:59+08:00", "11-10 23:59"),
            ("2027-01-01T00:00:00.000+08:00", "2027-01-01 00:00"),
            ("2027-01-01", nil), ("2027-01-01T00:00:00Z", nil), ("bad", nil),
        ] {
            var card = base
            card["coupon_end_at"] = value
            XCTAssertEqual(ProductCoupon(card, now: now)?.expires, expected, value)
        }
    }

    func testIncompleteOrInvalidCardDoesNotExposeCoupon() {
        let mutations: [(String, Any)] = [
            ("price_fen", NSNull()), ("coupon_fen", -1), ("coupon_fen", 0),
            ("coupon_fen", true), ("coupon_fen", 12.5), ("coupon_fen", 2000),
            ("final_price_fen", NSNull()), ("final_price_fen", -1), ("price_fen", Int64.min),
            ("availability", "off_shelf"), ("availability", "price_unavailable"),
            ("rebate_basis", "amount_unknown"), (ProductCardMapper.pricePendingKey, true),
        ]
        for (key, value) in mutations {
            var card = base
            card[key] = value
            XCTAssertNil(ProductCoupon(card), "\(key)=\(value)")
        }
    }

    func testQualifiersUseOnlyServerFieldAndAppearInVoiceOver() {
        var product = base
        product["spec_text"] = "多种规格"
        product["title"] = "¥1 起"
        let plain = ProductCardMapper.map(product, texts: { _ in "" }).data
        XCTAssertEqual(plain.price.mainAmount, "¥12.34")
        XCTAssertTrue(plain.notes.isEmpty)
        product["price_spec_hint"] = "price_from"
        let lowerBound = ProductCardMapper.map(product, texts: { _ in "" }).data
        XCTAssertEqual(lowerBound.price.mainAmount, "¥12.34 起")
        XCTAssertTrue(lowerBound.price.mainAccessibilityText.hasSuffix("12.34 元 起"))
        XCTAssertTrue(lowerBound.notes.isEmpty)
        product["price_spec_hint"] = "spec_uncertain"
        let uncertain = ProductCardMapper.map(product, texts: { _ in "" }).data
        XCTAssertEqual(uncertain.price, plain.price)
        XCTAssertEqual(uncertain.notes, ["规格以下单页为准"])
    }
}

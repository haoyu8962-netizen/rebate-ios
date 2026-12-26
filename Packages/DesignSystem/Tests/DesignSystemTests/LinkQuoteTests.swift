import DesignSystem
import Foundation
import XCTest

final class LinkQuoteTests: XCTestCase {
    func testCalendarUsesShanghaiDayBoundaryAndHandlesFractionalTimestamps() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-31T16:00:00Z"))
        let millis = Int64(now.timeIntervalSince1970 * 1000)
        XCTAssertEqual(CouliFormat.linkQuote("2026-12-31T16:00:00Z", nowMillis: millis), "00:00")
        XCTAssertEqual(CouliFormat.linkQuote("2027-01-01T10:01:21.572+08:00", nowMillis: millis), "10:01")
        XCTAssertEqual(CouliFormat.linkQuote("2026-12-31T15:59:59Z", nowMillis: millis), "12-31 23:59")
        XCTAssertNil(CouliFormat.linkQuote(nil, nowMillis: millis))
        XCTAssertNil(CouliFormat.linkQuote("2026-12-01", nowMillis: millis))
    }

    func testPriceDoesNotInventOriginalPriceOrCouponAfterRequote() throws {
        let input: [String: Any] = ["platform": "jd", "final_price_fen": 1234, "client_price_pending": true]
        let price = try XCTUnwrap(ProductCardMapper.linkPrice(input))
        XCTAssertEqual(price.mainAmount, CouliFormat.money(fen: 1234))
        XCTAssertTrue(price.mainLabel.isEmpty)
        XCTAssertNil(price.subLine)
        XCTAssertNil(ProductCardMapper.linkPrice(["platform": "jd", "final_price_fen": 1234]))
    }
}

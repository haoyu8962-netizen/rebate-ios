import CouliNetwork
import Foundation
import ProductSearch
import XCTest

/// 走真实 ApiClient + 本机假服务，确保价格记录没有改变购买卡或复用购买的参数。
@MainActor
final class ProductPriceTrendTests: XCTestCase {
    private let samples = """
    {"status":"ok","points":[
        {"date":"2026-12-29","final_price_fen":1199},
        {"date":"2026-12-31","final_price_fen":1299},
        {"date":"2027-01-03","final_price_fen":1299}
    ],"start_date":"2026-12-29","window_days":30,"source_key":"price_trend.source","mode_price_fen":1299}
    """
    private let clock = SearchClock()
    private var allowed = true

    private func subject(platform: String = "taobao") -> ProductPriceTrendController {
        let api = makeSearchClient()
        return ProductPriceTrendController(
            api: api, platform: platform, productKey: "tb:milk",
            expected: api.currentOwnership(credentialsReadable: false).sessionOnly,
            clock: { [clock] in clock.now }, canRead: { [weak self] in self?.allowed == true }
        )
    }

    func testNoPrefetchAndOnlyOneRequestForRepeatedExpansions() async {
        SearchStubProtocol.install { _ in .hold("chart") }
        let model = subject()
        XCTAssertTrue(SearchStubProtocol.requests.isEmpty)
        XCTAssertEqual(model.state, .idle)
        model.load()
        model.load()
        await eventually { SearchStubProtocol.isHeld("chart") }
        XCTAssertEqual(model.state, .loading)
        XCTAssertEqual(SearchStubProtocol.requests.first?.path, "/v1/products/tb:milk/price-trend")
        XCTAssertEqual(SearchStubProtocol.requests.first?.query, ["platform": "taobao"])
        SearchStubProtocol.release("chart", with: SearchFixtures.ok(samples))
        await eventually { model.state != .loading }
        guard case let .ready(chart) = model.state else { return XCTFail("缺价格曲线") }
        XCTAssertEqual(chart.points.map(\.day), [0, 2, 5], "保留跨年和没有记录的日期间距")
        XCTAssertEqual(chart.points.map(\.priceFen), [1199, 1299, 1299])
        XCTAssertEqual(chart.modeFen, 1299)
        let before = ["final_price_fen": 999, "coupon_fen": 50]
        let after = ["final_price_fen": 899, "coupon_fen": 0]
        XCTAssertEqual(model.quote(for: before)?.priceFen, 999)
        XCTAssertEqual(model.quote(for: after)?.priceFen, 899)
        XCTAssertEqual(model.quote(for: after)?.titleKey, "price_trend.title.general")
        model.load()
        XCTAssertEqual(model.state, .ready(chart), "复核不能改写历史或重新请求")
        XCTAssertEqual(SearchStubProtocol.requests.count, 1)
    }

    func testServerOwnsModeAndAbsenceIsPreserved() async {
        for replacement in ["", ",\"mode_price_fen\":null", ",\"mode_price_fen\":1199"] {
            let response = samples.replacingOccurrences(of: ",\"mode_price_fen\":1299", with: replacement)
            SearchStubProtocol.install { _ in SearchFixtures.ok(response) }
            let model = subject()
            model.load()
            await eventually { model.state != .loading }
            guard case let .ready(chart) = model.state else { return XCTFail("没有统计值也应显示曲线") }
            XCTAssertEqual(chart.modeFen, replacement.hasSuffix("1199") ? 1199 : nil)
        }
    }

    func testNoDataAndFewerThanTwoDaysNeverDrawStatistics() async {
        let empty = """
        {"status":"no_data","points":[],"start_date":null,"window_days":30,"source_key":"price_trend.source"}
        """
        let single = """
        {"status":"ok","points":[{"date":"2026-12-31","final_price_fen":1200}],
        "start_date":"2026-12-31","window_days":30,"source_key":"price_trend.source","mode_price_fen":1200}
        """
        for body in [empty, single] {
            SearchStubProtocol.install { _ in SearchFixtures.ok(body) }
            let model = subject()
            model.load()
            await eventually { model.state == .empty }
            model.load()
            XCTAssertEqual(model.state, .empty)
        }
    }

    func testInvalidTimelineAndMalformedPriceAreLocalFailures() async {
        for (before, after) in [
            ("2027-01-03", "2026-12-31"), ("2027-01-03", "2027-02-30"),
            ("2027-01-03", "2027-02-03"), ("1199", "false"), ("1199", "1.5"),
        ] {
            let body = samples.replacingOccurrences(of: before, with: after)
            SearchStubProtocol.install { _ in SearchFixtures.ok(body) }
            let model = subject()
            model.load()
            await eventually { model.state != .loading }
            guard case .failed = model.state else { return XCTFail("不能修补或绘制异常采样点") }
        }
    }

    func testServerErrorUsesDetailTextAndTraceSuffixOnce() async {
        SearchStubProtocol.install { _ in SearchFixtures.fail(50401) }
        let model = subject()
        model.load()
        await eventually { model.state != .loading }
        guard case let .failed(error) = model.state else { return XCTFail("只在走势模块提示失败") }
        XCTAssertEqual(error.code, 50401)
        XCTAssertEqual(error.traceId, SearchFixtures.trace)
        XCTAssertEqual(SearchErrorText.text(error, texts: TestTexts(), currentPlatform: model.platform), "oops（123456）")
        XCTAssertFalse(model.retryBlocked)
    }

    func testRateLimitBlocksRetryAndReopeningUntilExpiry() async {
        SearchStubProtocol.install { _ in SearchFixtures.fail(42901, headers: ["Retry-After": "2"]) }
        let model = subject()
        model.load()
        await eventually { model.retryBlocked }
        model.retry()
        model.load()
        XCTAssertEqual(SearchStubProtocol.requests.count, 1)
        guard case let .failed(error) = model.state else { return XCTFail("限流期间保留失败状态") }
        XCTAssertEqual(error.code, 42901)
        XCTAssertEqual(error.traceId, SearchFixtures.trace)
        let body = samples
        SearchStubProtocol.install { _ in SearchFixtures.ok(body) }
        clock.advance(6000)
        model.retry()
        await eventually { model.state != .loading }
        guard case .ready = model.state else { return XCTFail("到期应可单独重试") }
        XCTAssertEqual(SearchStubProtocol.requests.count, 1)
        XCTAssertEqual(SearchStubProtocol.requests.first?.path, "/v1/products/tb:milk/price-trend")
    }

    func testNoRequestWhenUnavailableAndLeaveCancelsTransport() async {
        SearchStubProtocol.install { _ in .hold("pending") }
        allowed = false
        let model = subject()
        model.load()
        XCTAssertEqual(model.state, .idle)
        XCTAssertNil(model.quote(for: ["final_price_fen": 888, "coupon_fen": 10]))
        allowed = true
        model.load()
        await eventually { SearchStubProtocol.isHeld("pending") }
        model.leave()
        await eventually { SearchStubProtocol.wasStopped("pending") }
        model.load()
        XCTAssertEqual(SearchStubProtocol.requests.count, 1)
        XCTAssertEqual(model.state, .idle)
    }

    func testDiscardInFlightResponseAfterAccessIsRevoked() async {
        SearchStubProtocol.install { _ in .hold("revoked") }
        let model = subject()
        model.load()
        await eventually { SearchStubProtocol.isHeld("revoked") }
        allowed = false
        SearchStubProtocol.release("revoked", with: SearchFixtures.ok(samples))
        await eventually { model.state == .idle }
    }

    func testTermsFollowPlatformAndCouponAndMissingPriceNeverBecomesZero() {
        let model = subject(platform: "pdd")
        XCTAssertNil(model.quote(for: ["coupon_fen": 888]))
        XCTAssertNil(model.quote(for: ["final_price_fen": false, "coupon_fen": 10]))
        XCTAssertNil(model.quote(for: ["final_price_fen": 123, "coupon_fen": 1, "availability": "off_shelf"]))
        let plain = model.quote(for: ["final_price_fen": 123, "coupon_fen": 0])
        XCTAssertEqual(plain?.titleKey, "price_trend.title.pdd.general")
        XCTAssertEqual(plain?.sourceKey, "price_trend.source.pdd.general")
        XCTAssertEqual(plain?.noteKey, "price_trend.mode.note.pdd.general")
        let coupon = model.quote(for: ["final_price_fen": 111, "coupon_fen": 12])
        XCTAssertEqual(coupon?.titleKey, "price_trend.title.pdd")
        XCTAssertEqual(coupon?.sourceKey, "price_trend.source.pdd")
        XCTAssertEqual(coupon?.noteKey, "price_trend.mode.note.pdd")
    }
}

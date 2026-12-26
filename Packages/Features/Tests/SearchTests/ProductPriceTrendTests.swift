import CouliNetwork
import Foundation
@testable import ProductSearch
import XCTest

@MainActor
final class ProductPriceTrendTests: XCTestCase {
    private let series = """
    {"status":"ok","start_date":"2024-02-29","window_days":30,"source_key":"price_trend.source",
    "points":[{"date":"2024-02-29","final_price_fen":1023},{"date":"2024-03-02","final_price_fen":999},
    {"date":"2024-03-29","final_price_fen":990}],"mode_price_fen":999}
    """
    private let empty = """
    {"status":"no_data","start_date":null,"window_days":30,"source_key":"price_trend.source","points":[]}
    """
    private let owner = RequestOwnership(account: nil, generation: 2, epoch: 3).sessionOnly
    private let product: [String: Any] = [
        "product_key": "tb:milk", "platform": "taobao", "availability": "ok",
        "price_fen": 1320, "coupon_fen": 320, "final_price_fen": 1000,
    ]

    private func parse(_ json: String, platform: String = "taobao") -> PriceTrendPhase? {
        ProductPriceTrend.parse(Data(json.utf8), platform: platform)
    }

    private func controller(_ api: SearchApi) -> PriceTrendController {
        PriceTrendController(api: api, platform: "taobao", productKey: "tb:milk") { [owner] in owner }
    }

    func testSeriesPreservesGapsAndServerModeWithoutRewritingLastPrice() {
        guard case let .ready(data) = parse(series) else { return XCTFail("走势未解析") }
        XCTAssertEqual(data.points.map(\.offsetDays), [0, 2, 29])
        XCTAssertEqual(data.points.first?.dayLabel, "02/29")
        XCTAssertEqual(data.points.last?.fen, 990)
        XCTAssertEqual(data.modeFen, 999)
        XCTAssertEqual(TrendQuote(product: product, platform: "taobao").currentFen, 1000)
        XCTAssertEqual(data.noteKey, "price_trend.mode.note")
    }

    func testMissingOrNullModeNotEstimatedAndInt64Kept() {
        for field in ["", ",\"mode_price_fen\":null"] {
            let body = series.replacingOccurrences(of: ",\"mode_price_fen\":999", with: field)
                .replacingOccurrences(of: "1023", with: "9007199254740993")
            guard case let .ready(trend) = parse(body) else { return XCTFail(body) }
            XCTAssertNil(trend.modeFen)
            XCTAssertEqual(trend.points.first?.fen, 9_007_199_254_740_993)
        }
    }

    func testQuoteAndSourceVariants() {
        for platform in ["taobao", "jd", "pdd"] {
            for coupon in [320, 0] {
                let suffix = (platform == "pdd" ? ".pdd" : "") + (coupon == 0 ? ".general" : "")
                let quote = TrendQuote(product: ["coupon_fen": coupon], platform: platform)
                XCTAssertEqual(quote.titleKey, "price_trend.title" + suffix)
                XCTAssertNil(quote.currentFen)
                let body = series.replacingOccurrences(of: "trend.source", with: "trend.source" + suffix)
                guard case let .ready(data) = parse(body, platform: platform) else { return XCTFail(body) }
                XCTAssertEqual(data.noteKey, "price_trend.mode.note" + suffix)
            }
        }
    }

    func testOnlyWellFormedEmptyStatesSuppressTheChart() {
        XCTAssertEqual(parse(empty), .noData)
        XCTAssertEqual(parse(empty.replacingOccurrences(of: "[]", with: "[],\"mode_price_fen\":null")), .noData)
        let single = """
        {"status":"ok","start_date":"2026-01-01","window_days":30,"source_key":"price_trend.source",
        "points":[{"date":"2026-01-01","final_price_fen":0}],"mode_price_fen":0}
        """
        XCTAssertEqual(parse(single), .noData)
        XCTAssertNil(parse(empty.replacingOccurrences(of: "null", with: "\"2026-01-01\"")))
        XCTAssertNil(parse(empty.replacingOccurrences(of: "[]", with: "[],\"mode_price_fen\":123")))
        XCTAssertNil(parse(empty.replacingOccurrences(of: "no_data", with: "ok")))
        XCTAssertNil(parse(empty.replacingOccurrences(of: "no_data", with: "disabled")))
    }

    func testRejectsInvalidDatesOrderPricesAndSchemaWithoutSilentlyDroppingPoints() {
        for (find, replace) in [
            ("2024-02-29", "2023-02-29"), ("2024-03-02", "2024-3-02"), ("2024-03-02", "2024-02-29"),
            ("2024-03-02", "2024-02-28"), ("2024-03-29", "2024-03-30"), ("2024-03-29", "2024-03-28Z"),
            ("start_date", "missing"), ("2024-03-02", "2024-13-01"), ("1023", "null"), ("1023", "false"),
            ("1023", "1.25"), ("1023", "1.0"), ("1023", "-1"), ("1023", "\"1023\""),
            ("1023", "9223372036854775808"), ("mode_price_fen\":999", "mode_price_fen\":-1"),
            ("trend.source", "trend.source.pdd"), ("trend.source", "trend.unknown"), ("days\":30", "days\":31"),
        ] {
            XCTAssertNil(parse(series.replacingOccurrences(of: find, with: replace)), "\(find) → \(replace)")
        }
    }

    func testLazyLoadUsesRealPublicOperationAndOnlyThePlatformQuery() async {
        let api = makeSearchClient()
        let ui = PriceTrendController(api: api, platform: "taobao", productKey: "tb:milk") {
            api.currentOwnership(credentialsReadable: false).sessionOnly
        }
        SearchStubProtocol.install { [series] _ in SearchFixtures.ok(series) }
        XCTAssertEqual(ui.phase, .folded)
        XCTAssertTrue(ui.matches(product))
        XCTAssertTrue(SearchStubProtocol.requests.isEmpty)
        ui.expand()
        ui.expand()
        await eventually { ui.phase != .loading }
        XCTAssertEqual(ui.phase, parse(series))
        XCTAssertEqual(SearchStubProtocol.requests.count, 1)
        XCTAssertEqual(SearchStubProtocol.requests.first?.path, "/v1/products/tb:milk/price-trend")
        XCTAssertEqual(SearchStubProtocol.requests.first?.query, ["platform": "taobao"])
    }

    func testMissingConsentOrMismatchedAndOffShelfProductsDoNotShowPanel() async {
        let api = ManualSearchApi()
        let basic = PriceTrendController(api: api, platform: "taobao", productKey: "tb:milk") { nil }
        XCTAssertFalse(basic.matches(product))
        basic.expand()
        await settle()
        XCTAssertEqual(api.count, 0)
        let ui = controller(api)
        for (key, value) in ["availability": "off_shelf", "platform": "jd", "product_key": "tb:other"] {
            var other = product
            other[key] = value
            XCTAssertFalse(ui.matches(other))
        }
    }

    func testFoldAndLeaveInvalidateInFlightRequests() async {
        let api = ManualSearchApi()
        let ui = controller(api)
        ui.expand()
        await eventually { api.count == 1 }
        XCTAssertEqual(api.expectedSeen.compactMap(\.self).first, owner)
        ui.fold()
        XCTAssertFalse(api.isValid(0))
        ui.expand()
        await eventually { api.count == 2 }
        api.respond(1, SearchFixtures.envelope(0, data: series))
        await eventually { ui.phase != .loading }
        api.respond(0, SearchFixtures.envelope(0, data: empty))
        await settle()
        XCTAssertEqual(ui.phase, parse(series))
        ui.fold()
        ui.expand()
        await eventually { api.count == 3 }
        ui.leave()
        XCTAssertFalse(api.isValid(2))
        api.respond(2, SearchFixtures.envelope(0, data: series))
        ui.expand()
        await settle()
        XCTAssertEqual(ui.phase, .folded)
        XCTAssertEqual(api.count, 3)
    }

    func testIdentityChangeDropsReply() async {
        let api = ManualSearchApi()
        final class Session {
            var owner: RequestOwnership?
        }
        let active = Session()
        active.owner = owner
        let ui = PriceTrendController(api: api, platform: "taobao", productKey: "tb:milk") { active.owner }
        ui.expand()
        await eventually { api.count == 1 }
        active.owner = RequestOwnership(account: nil, generation: 3, epoch: 3).sessionOnly
        api.respond(0, SearchFixtures.envelope(0, data: series))
        await eventually { ui.phase == .folded }
    }

    func testRateLimitSurvivesFolding() async {
        let api = ManualSearchApi()
        let ui = controller(api)
        ui.expand()
        await eventually { api.count == 1 }
        api.respond(0, SearchFixtures.envelope(42901, data: "null"))
        await eventually { ui.retryBlocked }
        ui.retry()
        ui.fold()
        ui.expand()
        XCTAssertEqual(ui.phase, .folded)
        await eventually { !ui.retryBlocked }
        XCTAssertEqual(api.count, 1)
        ui.expand()
        await eventually { api.count == 2 }
        api.respond(1, SearchFixtures.envelope(0, data: empty))
        await eventually { ui.phase == .noData }
    }

    func testMalformedReplyIsRetryable() async {
        let api = ManualSearchApi()
        let ui = controller(api)
        ui.expand()
        await eventually { api.count == 1 }
        api.respond(0, SearchFixtures.envelope(0, data: "{}"))
        await eventually { ui.phase != .loading }
        guard case .failed = ui.phase else { return XCTFail("损坏回包应当可重试") }
        ui.retry()
        await eventually { api.count == 2 }
        api.respond(1, SearchFixtures.envelope(0, data: empty))
        await eventually { ui.phase == .noData }
    }
}

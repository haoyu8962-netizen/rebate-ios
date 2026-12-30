import CouliNetwork
import Foundation
import ProductSearch
import XCTest

/// 购买复核只替换当前价。走势采样、最常见价与旧页面的读取权限各自独立。
@MainActor
final class ProductTrendRequoteTests: XCTestCase {
    private let history = """
    {"status":"ok","points":[
      {"date":"2026-11-28","final_price_fen":3301},
      {"date":"2026-12-02","final_price_fen":4217},
      {"date":"2026-12-04","final_price_fen":3301}
    ],"start_date":"2026-11-28","window_days":30,"source_key":"price_trend.source","mode_price_fen":3301}
    """

    private func subject(_ api: ApiClient, platform: String = "taobao") -> ProductPriceTrendController {
        let owner = api.currentOwnership(credentialsReadable: false).sessionOnly
        return ProductPriceTrendController(
            api: api, platform: platform, productKey: platform == "pdd" ? "pdd:milk" : "tb:milk", expected: owner
        ) {
            api.currentOwnership(credentialsReadable: false).sessionOnly == owner
        }
    }

    func testRequoteKeepsExactFinalPriceWhileCouponIsUnknownAndDoesNotRewriteHistory() async throws {
        SearchStubProtocol.install { [history] _ in SearchFixtures.ok(history) }
        let model = subject(makeSearchClient())
        defer { model.leave() }
        XCTAssertEqual(model.quote(for: ["final_price_fen": 4678, "coupon_fen": 1000])?.priceFen, 4678)
        model.load()
        await eventually { model.state != .loading }
        guard case let .ready(series) = model.state else { return XCTFail("缺初始走势") }
        let pending: [String: Any] = [
            "availability": "ok", "client_price_pending": true, "final_price_fen": 5178,
            "coupon_fen": NSNull(), "price_fen": NSNull(), "est_net_price_fen": NSNull(),
            "rebate_min_fen": 123, "rebate_max_fen": 234,
        ]
        let quote = try XCTUnwrap(model.quote(for: pending), "券额仍在补齐，不能因此销毁整个面板")
        XCTAssertEqual(quote.priceFen, 5178, "只取本次复核的整数分，不减返利、不沿用旧价或最后一个采样价")
        XCTAssertEqual(series.points.map(\.priceFen), [3301, 4217, 3301])
        XCTAssertEqual(series.points.map(\.day), [0, 4, 6])
        XCTAssertEqual(series.modeFen, 3301)
        for coupon in [0, 500] {
            var filled = pending
            filled["client_price_pending"] = nil
            filled["price_fen"] = 5178 + coupon
            filled["coupon_fen"] = coupon
            let current = try XCTUnwrap(model.quote(for: filled))
            XCTAssertEqual(current.priceFen, 5178)
            XCTAssertEqual(current.titleKey, coupon == 0 ? "price_trend.title.general" : "price_trend.title")
            XCTAssertEqual(current.sourceKey, coupon == 0 ? "price_trend.source.general" : "price_trend.source")
            XCTAssertEqual(current.noteKey, coupon == 0 ? "price_trend.mode.note.general" : "price_trend.mode.note")
            model.load()
            XCTAssertEqual(model.state, .ready(series))
        }
        XCTAssertEqual(SearchStubProtocol.requests.count, 1)
    }

    func testOnlyAnExplicitPendingRequoteCanOmitCouponAndNeverInventAPrice() {
        let model = subject(makeSearchClient(), platform: "pdd")
        let pending: [String: Any] = ["client_price_pending": true, "availability": "ok", "final_price_fen": 2021]
        XCTAssertEqual(model.quote(for: pending)?.priceFen, 2021)
        XCTAssertNil(model.quote(for: ["availability": "ok", "final_price_fen": 2021, "coupon_fen": NSNull()]))
        XCTAssertNil(model.quote(for: ["client_price_pending": 1, "final_price_fen": 2021]))
        for value in [NSNull(), false, -1, 22.5, "2021"] as [Any] {
            var invalid = pending
            invalid["final_price_fen"] = value
            XCTAssertNil(model.quote(for: invalid))
        }
        for status in ["off_shelf", "price_unavailable"] {
            var invalid = pending
            invalid["availability"] = status
            XCTAssertNil(model.quote(for: invalid))
        }
        for coupon in [false, -1, 22.5, "500"] as [Any] {
            XCTAssertNil(model.quote(for: ["final_price_fen": 2021, "coupon_fen": coupon]))
        }
    }

    func testChangingSessionAfterExpansionHidesLoadedSeriesAndNewPageReadsOnlyItsOwnData() async {
        SearchStubProtocol.install { [history] _ in SearchFixtures.ok(history) }
        let api = makeSearchClient()
        let first = subject(api)
        defer { first.leave() }
        first.load()
        await eventually { first.state != .loading }
        guard case let .ready(before) = first.state else { return XCTFail("缺第一代会话的历史") }
        XCTAssertEqual(before.modeFen, 3301)
        let generation = api.sessionGeneration
        api.signOut()
        XCTAssertNotEqual(api.sessionGeneration, generation)
        let card = ["final_price_fen": 5178, "coupon_fen": 500]
        XCTAssertNil(first.quote(for: card))
        first.load()
        first.retry()
        XCTAssertEqual(first.state, .idle, "不能只挡新请求，还要撤掉已展开的旧采样和统计")
        XCTAssertEqual(SearchStubProtocol.requests.count, 1)
        let replacement = history.replacingOccurrences(of: "3301", with: "4777")
        SearchStubProtocol.install { _ in SearchFixtures.ok(replacement) }
        let second = subject(api)
        defer { second.leave() }
        XCTAssertEqual(second.state, .idle)
        XCTAssertEqual(second.quote(for: card)?.priceFen, 5178)
        second.load()
        await eventually { second.state != .loading }
        guard case let .ready(after) = second.state else { return XCTFail("新页面须独立取数") }
        XCTAssertEqual(after.points.map(\.priceFen), [4777, 4217, 4777])
        XCTAssertEqual(after.modeFen, 4777)
        XCTAssertEqual(first.state, .idle)
        XCTAssertEqual(SearchStubProtocol.requests.count, 1)
    }

    func testOldFailureAndTraceCannotFollowAnotherSessionOrBeRetriedThere() async {
        SearchStubProtocol.install { _ in SearchFixtures.fail(50401) }
        let api = makeSearchClient()
        let model = subject(api)
        defer { model.leave() }
        model.load()
        await eventually { model.state != .loading }
        guard case let .failed(error) = model.state else { return XCTFail("前提是旧会话走势加载失败") }
        XCTAssertEqual(error.traceId, SearchFixtures.trace)
        api.signOut()
        model.retry()
        model.load()
        await settle()
        XCTAssertEqual(model.state, .idle, "旧账号的失败详情和追踪号不得带入下一次使用")
        XCTAssertEqual(SearchStubProtocol.requests.count, 1)
    }
}

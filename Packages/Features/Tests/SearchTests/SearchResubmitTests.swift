import CouliNetwork
import Foundation
import ProductSearch
@testable import Search
import XCTest

/// app-search §6 结果页改词。独立核对端口收到的第一条请求，避免只重画排序和筛选控件。
@MainActor
final class SearchResubmitTests: XCTestCase {
    private let previous = SearchConditions(
        keyword: "milk tea", platform: "jd", sort: "final_price_asc", hasCoupon: true,
        priceMinFen: 2000, priceMaxFen: 5000
    )
    private let replacement = SearchConditions(keyword: "coffee pot", platform: "jd")
    private let api = ManualSearchApi()

    private func checkRequest(_ index: Int, _ expected: SearchConditions) async throws {
        await eventually { self.api.count > index }
        let query = try XCTUnwrap(api.count > index ? api.call(index).query : nil)
        XCTAssertEqual(api.count, index + 1)
        XCTAssertEqual(api.call(index).operationId, "searchProducts")
        var url = URLComponents()
        url.percentEncodedQuery = query
        let items = try XCTUnwrap(url.queryItems)
        var wanted = [
            "q": expected.keyword, "platform": try XCTUnwrap(expected.platform), "sort": expected.sort,
        ]
        if expected.hasCoupon {
            wanted["has_coupon"] = "true"
        }
        if let min = expected.priceMinFen {
            wanted["price_min_fen"] = String(min)
        }
        if let max = expected.priceMaxFen {
            wanted["price_max_fen"] = String(max)
        }
        XCTAssertEqual(items.count, wanted.count, query)
        for (key, value) in wanted {
            XCTAssertEqual(items.filter { $0.name == key }.compactMap(\.value), [value], query)
        }
        XCTAssertFalse(items.contains { $0.name == "cursor" })
    }

    private func reply(_ index: Int, to controller: SearchController) async {
        let item = SearchFixtures.card("jd:item\(index)", platform: "jd")
        api.respond(index, SearchFixtures.envelope(0, data: SearchFixtures.page([item], more: true)))
        await eventually { controller.snapshot.phase == .content && controller.inFlightCount == 0 }
        XCTAssertEqual(controller.snapshot.items.first?["product_key"] as? String, "jd:item\(index)")
        XCTAssertEqual(api.count, index + 1)
    }

    func testChangingKeywordOnFilteredJDResultsResetsBeforeTheOnlyNewRequest() async throws {
        let controller = SearchController(api: api, config: FakeSearchConfig())
        controller.open(query: previous.keyword, platform: "jd")
        var conditions = SearchConditions(keyword: previous.keyword, platform: "jd")
        try await checkRequest(0, conditions)
        await reply(0, to: controller)
        XCTAssertTrue(controller.selectSort(previous.sort))
        conditions.sort = previous.sort
        try await checkRequest(1, conditions)
        await reply(1, to: controller)
        XCTAssertTrue(controller.setFilters(hasCoupon: true, minFen: 2000, maxFen: 5000))
        try await checkRequest(2, previous)
        await reply(2, to: controller)
        let round = controller.snapshot.queryRound
        var changes = 0
        controller.onResultSourceChanged = { changes += 1 }
        XCTAssertTrue(controller.submit("  coffee   pot\n"))
        XCTAssertEqual(controller.snapshot.conditions, replacement)
        XCTAssertEqual(controller.snapshot.queryRound, round + 1)
        XCTAssertEqual(changes, 1)
        try await checkRequest(3, replacement)
        await reply(3, to: controller)
        XCTAssertEqual(controller.snapshot.conditions, replacement)
        XCTAssertEqual(controller.snapshot.queryRound, round + 1)
        XCTAssertEqual(changes, 1)
    }

    func testRestoredDraftIsNotSubmittedUntilPickedAndLateOldPageCannotRestoreFilters() async throws {
        let state = SearchPageState(
            conditions: previous, input: replacement.keyword, scrollAnchor: 2, scrollOffset: -14
        )
        let restored = try XCTUnwrap(SearchPageState.decode(state.encoded()))
        let controller = SearchController(api: api, config: FakeSearchConfig())
        let page = SearchPageConfig(
            controller: controller, history: SearchHistory(), texts: TestTexts(),
            initialQuery: "old route", initialPlatform: "taobao", restored: restored
        )
        XCTAssertFalse(page.start())
        try await checkRequest(0, previous)
        XCTAssertEqual(page.state(), state)
        XCTAssertEqual(page.restoreTarget?.index, 2)
        let round = controller.snapshot.queryRound
        page.searchByName(page.input)
        page.flushState()
        try await checkRequest(1, replacement)
        XCTAssertFalse(api.isValid(0))
        XCTAssertTrue(api.isValid(1))
        XCTAssertEqual(controller.snapshot.queryRound, round + 1)
        XCTAssertNil(page.restoreTarget)
        XCTAssertEqual(page.state(), SearchPageState(conditions: replacement, input: replacement.keyword))
        await reply(1, to: controller)
        api.respond(0, SearchFixtures.envelope(0, data: SearchFixtures.page(
            [SearchFixtures.card("jd:late", platform: "jd")], more: true
        )))
        await settle()
        XCTAssertEqual(controller.snapshot.items.first?["product_key"] as? String, "jd:item1")
        XCTAssertEqual(controller.snapshot.conditions, replacement)
        XCTAssertEqual(api.count, 2)
    }

    func testErrorRetryKeepsBothBoundsCouponAndSort() async throws {
        let controller = SearchController(api: api, config: FakeSearchConfig())
        controller.restore(previous)
        try await checkRequest(0, previous)
        api.respond(0, SearchFixtures.envelope(50401, data: "{}"))
        await eventually { controller.snapshot.phase == .error }
        var changes = 0
        controller.onResultSourceChanged = { changes += 1 }
        XCTAssertTrue(controller.retry())
        try await checkRequest(1, previous)
        await reply(1, to: controller)
        XCTAssertEqual(controller.snapshot.conditions, previous)
        XCTAssertEqual(changes, 0)
    }

    /// 客户端原有的空白归一规则。相同关键词重查不应被当成换词。
    func testResubmittingSameNormalizedKeywordKeepsFilters() async throws {
        let controller = SearchController(api: api, config: FakeSearchConfig())
        controller.restore(previous)
        try await checkRequest(0, previous)
        await reply(0, to: controller)
        let round = controller.snapshot.queryRound
        var changes = 0
        controller.onResultSourceChanged = { changes += 1 }
        XCTAssertTrue(controller.submit(" \tmilk   tea  "))
        try await checkRequest(1, previous)
        await reply(1, to: controller)
        XCTAssertEqual(controller.snapshot.queryRound, round + 1)
        XCTAssertEqual(controller.snapshot.conditions, previous)
        XCTAssertEqual(changes, 0)
    }

    func testRejectedDraftNeverClearsCurrentResultsOrFilters() async throws {
        let controller = SearchController(api: api, config: FakeSearchConfig())
        controller.restore(previous)
        try await checkRequest(0, previous)
        await reply(0, to: controller)
        let round = controller.snapshot.queryRound
        let shown = try XCTUnwrap(controller.snapshot.shownSeq)
        var changes = 0
        controller.onResultSourceChanged = { changes += 1 }
        for rejected in [" \n ", String(repeating: "a", count: SearchQuery.keywordMax + 1)] {
            XCTAssertFalse(controller.submit(rejected))
            XCTAssertEqual(controller.snapshot.conditions, previous)
            XCTAssertEqual(controller.snapshot.queryRound, round)
            XCTAssertEqual(controller.snapshot.shownSeq, shown)
            XCTAssertEqual(controller.snapshot.phase, .content)
        }
        await settle()
        XCTAssertEqual(api.count, 1)
        XCTAssertEqual(changes, 0)
    }
}

import Foundation
import ProductSearch
@testable import Search
import XCTest

@MainActor
final class SearchEditingTests: XCTestCase {
    func testLocalMatchesStartWithHistoryHandleCaseAndLimitTheList() {
        let history = ["牛奶", "牛肉", "手套", "儿童牛奶"]
        let hot = ["牛肉", "牛排", "牛仔裤", "牛奶糖", "牛肉干", "牛油"]
        XCTAssertEqual(
            SearchHistoryView.matching(" 牛 ", history: history, hotWords: hot),
            ["牛奶", "牛肉", "牛排", "牛仔裤", "牛奶糖", "牛肉干"]
        )
        XCTAssertEqual(SearchHistoryView.matching("mIL", history: ["Milk"], hotWords: ["milk", "milky"]),
                       ["Milk", "milky"])
        XCTAssertEqual(SearchHistoryView.matching("  ", history: history, hotWords: hot), [])
    }

    func testSearchByNameWithoutTitleAsksForInputAndKeepsRawTextOutOfKeywords() {
        let api = ManualSearchApi()
        let page = SearchPageConfig(
            controller: SearchController(api: api, config: FakeSearchConfig()),
            history: SearchHistory(), texts: TestTexts(), initialQuery: nil, initialPlatform: nil
        )
        page.start()
        let link = "https://e.tb.cn/h.Demo"
        XCTAssertEqual(page.keywordSuggestions(["milk", link, "coffee"]), ["milk", "coffee"])
        page.searchByName(link)
        XCTAssertEqual(page.focusInputRequest, 1)
        XCTAssertTrue(page.input.isEmpty)
        page.searchByName("")
        XCTAssertEqual(page.focusInputRequest, 2)
        XCTAssertTrue(page.history.keywords.isEmpty)
        XCTAssertEqual(api.count, 0)
        page.leave()
        page.searchByName("milk")
        XCTAssertTrue(page.input.isEmpty)
        XCTAssertEqual(page.focusInputRequest, 2)
    }

    func testCancelAndRetryKeepTheOriginalQueryWhereasNewWordsAndPlatformsResetFiltersOnce() async {
        let api = ManualSearchApi()
        let page = SearchPageConfig(
            controller: SearchController(api: api, config: FakeSearchConfig()),
            history: SearchHistory(), texts: TestTexts(), initialQuery: nil, initialPlatform: nil,
            restored: SearchPageState(
                conditions: SearchConditions(keyword: "milk", platform: "jd", sort: "sales_desc",
                                             hasCoupon: true, priceMinFen: 1500),
                input: "milk", priceDraftMin: "20", scrollAnchor: 0
            )
        )
        page.start()
        await eventually { api.count == 1 }
        let snapshot = page.controller.snapshot
        page.input = "draft"
        page.cancelEditing()
        XCTAssertEqual(page.input, "milk")
        XCTAssertEqual(page.controller.snapshot.conditions, snapshot.conditions)
        XCTAssertEqual(page.priceDraftMin, "20")
        XCTAssertEqual(page.scrollAnchor, 0)
        XCTAssertEqual(api.count, 1)
        api.respond(0, SearchFixtures.envelope(50001, data: "{}"))
        await eventually { page.controller.snapshot.phase == .error }
        XCTAssertTrue(page.controller.retry())
        await eventually { api.count == 2 }
        XCTAssertEqual(api.call(1).query, api.call(0).query)
        page.input = "new word"
        XCTAssertTrue(page.submitInput())
        await eventually { api.count == 3 }
        XCTAssertEqual(page.controller.snapshot.conditions, SearchConditions(keyword: "new word", platform: "jd"))
        XCTAssertNil(page.priceDraftMin)
        XCTAssertEqual(page.history.keywords, ["new word"])
        let empty = SearchFixtures.envelope(0, data: SearchFixtures.page([], more: false))
        api.respond(1, empty)
        api.respond(2, empty)
        await eventually { page.controller.snapshot.phase == .empty }
        XCTAssertTrue(page.controller.setFilters(hasCoupon: true, minFen: 900, maxFen: nil))
        await eventually { api.count == 4 }
        page.switchPlatform(to: "taobao")
        await eventually { api.count == 5 }
        XCTAssertEqual(page.controller.snapshot.conditions, SearchConditions(keyword: "new word", platform: "taobao"))
        api.respond(3, empty)
        api.respond(4, empty)
        await eventually { page.controller.snapshot.phase == .empty }
        XCTAssertEqual(api.count, 5)
    }

    func testFilteredEmptyClearsOnlyCouponAndPricesWithOneRequest() async {
        let api = ManualSearchApi()
        let config = SearchConditions(keyword: "milk", platform: "jd", sort: "sales_desc",
                                      hasCoupon: true, priceMinFen: 500)
        let page = SearchPageConfig(
            controller: SearchController(api: api, config: FakeSearchConfig()),
            history: SearchHistory(), texts: TestTexts(), initialQuery: nil, initialPlatform: nil,
            restored: SearchPageState(conditions: config, input: "milk", priceDraftMin: "5")
        )
        page.start()
        await eventually { api.count == 1 }
        let response = SearchFixtures.envelope(0, data: SearchFixtures.page([], more: false))
        api.respond(0, response)
        await eventually { page.controller.snapshot.phase == .empty }
        page.clearAppliedFilters()
        page.clearAppliedFilters()
        await eventually { api.count == 2 }
        XCTAssertEqual(page.controller.snapshot.conditions,
                       SearchConditions(keyword: "milk", platform: "jd", sort: "sales_desc"))
        XCTAssertNil(page.priceDraftMin)
        api.respond(1, response)
        await eventually { page.controller.snapshot.phase == .empty }
        XCTAssertEqual(api.count, 2)
    }

    func testInvalidLongQueryDoesNotClearExistingSortAndPrice() async {
        let api = ManualSearchApi()
        let config = SearchConditions(keyword: "milk", platform: "jd", sort: "sales_desc", priceMaxFen: 1000)
        let page = SearchPageConfig(
            controller: SearchController(api: api, config: FakeSearchConfig()),
            history: SearchHistory(), texts: TestTexts(), initialQuery: nil, initialPlatform: nil,
            restored: SearchPageState(conditions: config, input: "milk")
        )
        page.start()
        await eventually { api.count == 1 }
        page.input = String(repeating: "a", count: SearchQuery.keywordMax + 1)
        XCTAssertFalse(page.submitInput())
        XCTAssertEqual(page.controller.snapshot.conditions, config)
        XCTAssertEqual(api.count, 1)
        api.respond(0, SearchFixtures.envelope(0, data: SearchFixtures.page([], more: false)))
        await eventually { page.controller.snapshot.phase == .empty }
    }
}

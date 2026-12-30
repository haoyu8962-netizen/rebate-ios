@testable import Couli
import DesignSystem
import Foundation
import ProductSearch
import Router
import Search
import SwiftUI
import UIKit
import XCTest

/// app-search §2、BR-TEXT-14 表 C。通过真实搜索页上的清除按钮，核对控制器轮次与本地传输层收到的查询。
@MainActor
final class SearchFilteredEmptyTests: MeTestCase {
    private let path = "/v1/products/search"
    private let keyword = "旅行保温杯"
    private let clearLabel = "清除筛选条件"

    func testJDSalesAndBothFiltersClearInOneSearchKeepingTheRecommendation() async throws {
        let screen = try await open(platform: "jd", recommended: true)
        defer { screen.close() }
        try await sort(screen, by: "sales_desc")
        let range = screen.page.texts.format(SearchKeys.filterPriceRange, [
            "min": CouliFormat.money(fen: 2090), "max": CouliFormat.money(fen: 4805),
        ])
        XCTAssertTrue(range.contains("¥20.9") && range.contains("¥48.05"))
        try await filterAndClear(screen, coupon: true, minFen: 2090, maxFen: 4805,
                                 conditions: "只看有券、" + range)
    }

    func testCouponOnlyWithoutRecommendationsStillOffersClear() async throws {
        let screen = try await open(platform: "taobao", recommended: false)
        defer { screen.close() }
        try await filterAndClear(screen, coupon: true, minFen: nil, maxFen: nil, conditions: "只看有券")
    }

    func testOneSidedPricesKeepTheCorrectDirectionAndCouponOrder() async throws {
        let screen = try await open(platform: "taobao", recommended: true)
        defer { screen.close() }
        try await filterAndClear(screen, coupon: false, minFen: 10000, maxFen: nil, conditions: "券后 ¥100 以上")
        try await filterAndClear(screen, coupon: false, minFen: nil, maxFen: 4800, conditions: "券后 ¥48 以下")
        try await filterAndClear(screen, coupon: true, minFen: 10000, maxFen: nil,
                                 conditions: "只看有券、券后 ¥100 以上")
    }

    func testPlatformAndSortAloneStayInTheOrdinaryEmptyState() async throws {
        let screen = try await open(platform: "jd", recommended: true)
        defer { screen.close() }
        try await sort(screen, by: "sales_desc")
        try await sort(screen, by: "final_price_asc")
        XCTAssertEqual(requests("GET", path).count, 3)
    }

    func testCouponOnlyRecommendationsExplainTheyIgnoreKeywordAndFilters() async throws {
        let screen = try await open(platform: "taobao", recommended: true)
        defer { screen.close() }
        XCTAssertTrue(screen.page.controller.setFilters(hasCoupon: true, minFen: nil, maxFen: nil))
        try await rendered(screen, count: 2, conditions: "只看有券")
        let query = try lastQuery()
        XCTAssertEqual(query["has_coupon"], "true")
        XCTAssertNil(query["price_min_fen"])
        XCTAssertNil(query["price_max_fen"])

        let nodes = A11yTree.elements(screen.canvas.root)
        XCTAssertTrue(nodes.contains { $0.label == "看看淘宝的其他商品" })
        let note = try XCTUnwrap(nodes.first { $0.label == "淘宝推荐商品，不受当前关键词和筛选条件限制" },
                                 A11yTree.dump(nodes))
        XCTAssertTrue(screen.canvas.window.bounds.intersects(note.frame))
        XCTAssertFalse(nodes.contains { $0.label.contains("不受当前关键词和价格区间限制") })
    }

    func testOldEmptyRoundCannotClearTheNextEmptyRoundsFilters() async throws {
        let screen = try await open(platform: "jd", recommended: true)
        defer { screen.close() }
        let controller = screen.page.controller
        XCTAssertTrue(controller.setFilters(hasCoupon: true, minFen: nil, maxFen: nil))
        try await rendered(screen, count: 2, conditions: "只看有券")
        let oldRound = controller.snapshot.queryRound
        XCTAssertTrue(controller.setFilters(hasCoupon: false, minFen: 10000, maxFen: nil))
        try await rendered(screen, count: 3, conditions: "券后 ¥100 以上")
        let currentRound = controller.snapshot.queryRound
        let conditions = screen.page.state().conditions
        let query = try lastQuery()
        XCTAssertEqual(currentRound, oldRound + 1)
        XCTAssertFalse(conditions.hasCoupon)
        XCTAssertEqual(conditions.priceMinFen, 10000)
        XCTAssertNil(conditions.priceMaxFen)
        XCTAssertNil(query["has_coupon"])
        XCTAssertEqual(query["price_min_fen"], "10000")
        XCTAssertNil(query["price_max_fen"])

        // SwiftUI 可以把同一个读屏节点改绑到新按钮。用旧按钮所属的轮次重放操作，再从现有页面点新按钮。
        XCTAssertFalse(controller.clearFilters(for: oldRound))
        XCTAssertEqual(controller.snapshot.queryRound, currentRound)
        XCTAssertEqual(controller.inFlightCount, 0)
        XCTAssertEqual(screen.page.state().conditions, conditions)
        await screen.canvas.pump()
        XCTAssertEqual(requests("GET", path).count, 3)
        XCTAssertEqual(try lastQuery(), query)
        XCTAssertEqual(controller.snapshot.queryRound, currentRound)
        XCTAssertEqual(controller.snapshot.phase, .empty)
        XCTAssertEqual(screen.page.state().conditions, conditions)
        let nodes = A11yTree.elements(screen.canvas.root)
        XCTAssertTrue(nodes.contains { $0.label == "当前筛选：券后 ¥100 以上" })
        let buttons = nodes.filter { $0.isButton && $0.label == self.clearLabel }
        let clear = try XCTUnwrap(buttons.count == 1 ? buttons.first : nil)
        XCTAssertFalse(clear.traits.contains(.notEnabled))
        XCTAssertTrue(screen.canvas.window.bounds.intersects(clear.frame))
        XCTAssertTrue(A11yTree.activate(clear))
        try await rendered(screen, count: 4, conditions: nil)
        XCTAssertEqual(controller.snapshot.queryRound, currentRound + 1)
        XCTAssertFalse(controller.snapshot.hasCoupon)
        XCTAssertNil(controller.snapshot.priceMinFen)
        XCTAssertNil(controller.snapshot.priceMaxFen)
    }

    private func filterAndClear(_ screen: Screen, coupon: Bool, minFen: Int64?, maxFen: Int64?,
                                conditions: String) async throws {
        let page = screen.page
        let controller = page.controller
        let sort = controller.snapshot.sort
        let before = requests("GET", path).count
        XCTAssertTrue(controller.setFilters(hasCoupon: coupon, minFen: minFen, maxFen: maxFen))
        try await rendered(screen, count: before + 1, conditions: conditions)
        let filtered = try lastQuery()
        XCTAssertEqual(filtered["has_coupon"], coupon ? "true" : nil)
        XCTAssertEqual(filtered["price_min_fen"], minFen.map(String.init))
        XCTAssertEqual(filtered["price_max_fen"], maxFen.map(String.init))
        let round = controller.snapshot.queryRound
        let buttons = A11yTree.elements(screen.canvas.root).filter { $0.isButton && $0.label == self.clearLabel }
        XCTAssertEqual(buttons.count, 1, "只应有一个清除入口")
        let clear = try XCTUnwrap(buttons.count == 1 ? buttons.first : nil)
        XCTAssertFalse(clear.traits.contains(.notEnabled))
        XCTAssertTrue(screen.canvas.window.bounds.intersects(clear.frame))
        XCTAssertTrue(A11yTree.activate(clear), "没有触发真实清除按钮")
        try await rendered(screen, count: before + 2, conditions: nil)
        XCTAssertEqual(controller.snapshot.queryRound, round + 1, "清除一次只能开始一轮搜索")
        XCTAssertEqual(controller.snapshot.sort, sort)
        XCTAssertEqual(page.state().input, keyword)
        XCTAssertEqual(page.state().conditions.keyword, keyword)
        XCTAssertFalse(controller.snapshot.hasCoupon)
        XCTAssertNil(controller.snapshot.priceMinFen)
        XCTAssertNil(controller.snapshot.priceMaxFen)
        XCTAssertFalse(page.showsPriceSheet)
        XCTAssertEqual(screen.app.router.path.last?.route, "Search")
        XCTAssertEqual(screen.search.history.keywords, [keyword])
    }

    private func sort(_ screen: Screen, by sort: String) async throws {
        let before = requests("GET", path).count
        XCTAssertTrue(screen.page.controller.selectSort(sort))
        try await rendered(screen, count: before + 1, conditions: nil)
        XCTAssertEqual(screen.page.controller.snapshot.sort, sort)
        XCTAssertEqual(try lastQuery()["sort"], sort)
    }

    private func rendered(_ screen: Screen, count: Int, conditions: String?) async throws {
        let page = screen.page
        let ready = await screen.canvas.wait { nodes in
            guard page.controller.snapshot.phase == .empty, page.controller.inFlightCount == 0,
                  self.requests("GET", self.path).count >= count else { return false }
            if let title = screen.recommendedTitle,
               !nodes.contains(where: { $0.isButton && $0.label.contains(title) }) {
                return false
            }
            if let conditions {
                return nodes.contains { $0.label == "当前筛选：" + conditions }
                    && nodes.contains { $0.isButton && $0.label == self.clearLabel }
            }
            return nodes.contains { $0.label == page.texts.text(SearchKeys.emptyMessage) }
        }
        let nodes = A11yTree.nodes(screen.canvas.root)
        XCTAssertTrue(ready, A11yTree.dump(nodes))
        XCTAssertEqual(requests("GET", path).count, count)
        let query = try lastQuery()
        XCTAssertEqual(query["q"], keyword)
        XCTAssertEqual(query["platform"], screen.platform)
        XCTAssertNil(query["cursor"])
        let state = page.controller.snapshot
        XCTAssertEqual(state.phase, .empty)
        XCTAssertEqual(state.keyword, keyword)
        XCTAssertEqual(page.input, keyword)
        XCTAssertEqual(state.platform, screen.platform)
        XCTAssertEqual(query["sort"] ?? "relevance", state.sort)
        let labels = nodes.filter(\.isElement).map(\.label)
        if let conditions {
            XCTAssertTrue(labels.contains("没有找到符合条件的商品"))
            XCTAssertEqual(labels.filter { $0.hasPrefix("当前筛选：") }, ["当前筛选：" + conditions])
            XCTAssertFalse(labels.contains(page.texts.text(SearchKeys.emptyMessage)))
        } else {
            XCTAssertTrue(labels.contains(page.texts.text(SearchKeys.emptyTitle)))
            XCTAssertTrue(labels.contains(page.texts.text(SearchKeys.emptyMessage)))
            XCTAssertFalse(labels.contains { $0.hasPrefix("当前筛选：") || $0 == self.clearLabel })
            XCTAssertNil(query["has_coupon"])
            XCTAssertNil(query["price_min_fen"])
            XCTAssertNil(query["price_max_fen"])
        }
        checkRecommendation(screen, nodes: nodes)
    }

    private func checkRecommendation(_ screen: Screen, nodes: [A11yNode]) {
        let items = screen.page.controller.snapshot.fallbackItems
        let cards = nodes.filter { $0.id.hasPrefix("search.fallback.") }
        guard let title = screen.recommendedTitle else {
            XCTAssertTrue(items.isEmpty)
            XCTAssertTrue(cards.isEmpty)
            return
        }
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?["platform"] as? String, screen.platform)
        XCTAssertEqual(items.first?["title"] as? String, title)
        XCTAssertFalse(cards.isEmpty)
        XCTAssertTrue(nodes.contains { $0.isElement && $0.isButton && $0.label.contains(title) })
    }

    private func lastQuery() throws -> [String: String] {
        let request = try XCTUnwrap(requests("GET", path).last)
        var parts = URLComponents()
        parts.percentEncodedQuery = request.query
        var result: [String: String] = [:]
        for item in try XCTUnwrap(parts.queryItems) {
            XCTAssertNil(result[item.name], "参数重复 \(item.name)")
            result[item.name] = try XCTUnwrap(item.value)
        }
        return result
    }

    @MainActor
    private struct Screen {
        let app: MeAppFixture
        let search: AppSearch
        let page: SearchPageConfig
        let canvas: A11yCanvas
        let platform: String
        let recommendedTitle: String?

        func close() {
            canvas.close()
            app.router.path.removeAll()
        }
    }

    private func open(platform: String, recommended: Bool) async throws -> Screen {
        try A11yTree.enable(self)
        script.ok("GET /v1/config", """
        {"kf":{},"features":{"search_status":{"taobao":"on","jd":"on","pdd":"off"},
          "platform_status":{"taobao":"on","jd":"on","pdd":"not_launched"}}}
        """)
        var item = try XCTUnwrap(DebugFakeSearch.first(platform).first)
        let title = "本地推荐杯"
        item["title"] = title
        item["image"] = NSNull()
        let data: [String: Any] = [
            "items": [], "next_cursor": NSNull(), "has_more": false, "fallback_items": recommended ? [item] : [],
        ]
        script.ok("GET " + path, DebugFakeSearch.json(data))
        let app = make(account: nil)
        await app.loadConfig()
        let search = AppSearch(network: app.network, config: app.config, privacy: app.routing.privacy,
                               routing: app.routing, restorationDefaults: defaults, credentialsReadable: { true })
        app.router.open(RouteRequest(route: "Search", values: ["q": .string(keyword), "platform": .string(platform)],
                                     from: .inApp))
        let destination = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(destination.route, "Search")
        let page = search.searchPage(destination)
        let view = NavigationStack(path: .constant([true])) {
            Color.clear.navigationDestination(for: Bool.self) { _ in SearchView(config: page) }
        }
        let screen = Screen(app: app, search: search, page: page,
                            canvas: A11yCanvas(AnyView(view), width: 390, height: 1400),
                            platform: platform, recommendedTitle: recommended ? title : nil)
        do {
            try await rendered(screen, count: 1, conditions: nil)
            return screen
        } catch {
            screen.close()
            throw error
        }
    }
}

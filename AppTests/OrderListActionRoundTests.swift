@testable import Couli
import Foundation
import OrderCore
import Orders
import Router
import XCTest

/// APP-08。只用真实页面配置、执行器与 OrderVisualStub 的实收请求。
@MainActor
final class OrderListActionRoundTests: OrderVisualTestCase {
    private let submitted = "保温杯"
    private let draft = " 另一个未提交的搜索  "

    func testStaleRetryRejectsSecondTapUntilTheFirstAttemptSettles() async throws {
        let page = try fresh(listScript())
        try await page.prepareStale()
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        _ = await page.stable { host, _ in
            controller.snapshot.phase == .stale && host.probes["orders.stale"] != nil
        }
        let cached = controller.snapshot
        XCTAssertNotNil(cached.staleAt)
        XCTAssertFalse(cached.items.isEmpty)
        let before = OrderVisualStub.orderRequests
        let firstPage = listRequest(["scope": "self"])
        // 成功外壳缺 items，读请求仅发一次。原缓存仍可重试，不引入断网自动重试。
        OrderVisualStub.update {
            $0.offline = false
            $0.pages["self"] = .malformed
        }
        XCTAssertTrue(controller.retryPage())
        XCTAssertTrue(controller.snapshot.refreshing)
        // 两次点击间不让出主线程，第二次必在首轮结算之前。
        XCTAssertFalse(controller.retryPage(), "不能取消第一轮、替换成另一次请求")
        XCTAssertEqual(controller.snapshot.query.round, cached.query.round + 1)
        XCTAssertTrue(controller.snapshot.refreshing)
        XCTAssertEqual(controller.snapshot.items, cached.items)
        _ = await page.stable { _, _ in !controller.snapshot.refreshing }
        XCTAssertEqual(OrderVisualStub.orderRequests, before + [firstPage])
        XCTAssertEqual(controller.snapshot.phase, .stale)
        XCTAssertEqual(controller.snapshot.items, cached.items)
        XCTAssertEqual(controller.snapshot.staleAt, cached.staleAt)

        OrderVisualStub.update { $0.pages["self"] = .data(OrderVisualStub.emptyPage) }
        XCTAssertTrue(controller.retryPage(), "上轮已结算，用户能重新尝试")
        XCTAssertTrue(controller.snapshot.refreshing)
        XCTAssertEqual(controller.snapshot.items, cached.items)
        _ = await page.stable { _, _ in !controller.snapshot.refreshing }
        XCTAssertEqual(controller.snapshot.query.round, cached.query.round + 2)
        XCTAssertEqual(OrderVisualStub.orderRequests, before + [firstPage, firstPage])
        XCTAssertEqual(controller.snapshot.phase, .empty)
        XCTAssertNil(controller.snapshot.staleAt)
        XCTAssertTrue(controller.snapshot.items.isEmpty)
    }

    func testClearAllFiltersInOneRoundKeepsShareScopeCommittedQueryAndUnsubmittedDraft() async throws {
        let (page, controller) = try await filteredEmpty()
        controller.updateSearchText(draft)
        let round = controller.snapshot.query.round
        let before = OrderVisualStub.orderRequests
        XCTAssertTrue(controller.clearFilters(for: round))
        let expected = OrderConditions(scope: "share", keyword: submitted)
        XCTAssertEqual(controller.snapshot.query.conditions, expected)
        XCTAssertEqual(controller.snapshot.query.round, round + 1)
        XCTAssertEqual(controller.snapshot.searchText, draft)
        XCTAssertFalse(controller.clearFilters(for: round), "同一个空态的再次回调已过时")
        _ = await page.stable { _, _ in controller.snapshot.phase == .empty }
        XCTAssertEqual(controller.snapshot.query.round, round + 1)
        XCTAssertEqual(controller.snapshot.query.conditions, expected)
        XCTAssertEqual(controller.snapshot.searchText, draft)
        XCTAssertEqual(OrderVisualStub.orderRequests, before + [listRequest(["scope": "share", "q": submitted])])
    }

    func testOldEmptyStateCannotClearANewerPlatformSelection() async throws {
        let (page, controller) = try await filteredEmpty()
        let oldRound = controller.snapshot.query.round
        let before = OrderVisualStub.orderRequests
        XCTAssertTrue(controller.setPlatform("jd"))
        _ = await page.stable { _, _ in controller.snapshot.phase == .empty }
        let expected = before + [listRequest([
            "scope": "share", "status_group": "credited", "platform": "jd",
            "paid_month": "2026-09", "q": submitted,
        ])]
        XCTAssertEqual(OrderVisualStub.orderRequests, expected)
        controller.updateSearchText(draft)
        let current = controller.snapshot
        XCTAssertNotEqual(oldRound, current.query.round)
        XCTAssertEqual(current.query.platform, "jd")
        XCTAssertFalse(controller.clearFilters(for: oldRound))
        _ = await page.stable { _, _ in controller.snapshot.phase == .empty }
        XCTAssertEqual(controller.snapshot.query, current.query)
        XCTAssertEqual(controller.snapshot.searchText, draft)
        XCTAssertEqual(OrderVisualStub.orderRequests, expected)
    }

    func testKeywordAloneDoesNotCountAsAClearableFilter() async throws {
        let (page, controller) = try await emptyList(OrderConditions(scope: "self", keyword: submitted))
        let before = [listRequest(["scope": "self", "q": submitted])]
        XCTAssertEqual(OrderVisualStub.orderRequests, before)
        controller.updateSearchText(draft)
        let current = controller.snapshot
        XCTAssertFalse(controller.clearFilters(for: current.query.round))
        _ = await page.stable { _, _ in controller.snapshot.phase == .empty }
        XCTAssertEqual(controller.snapshot.query, current.query)
        XCTAssertEqual(controller.snapshot.searchText, draft)
        XCTAssertEqual(OrderVisualStub.orderRequests, before)
    }

    private func filteredEmpty() async throws -> (OrderVisualHost, OrderListController) {
        let initial = OrderConditions(scope: "share", group: "credited", platform: "taobao",
                                      month: "2026-09", keyword: submitted)
        let result = try await emptyList(initial)
        XCTAssertEqual(OrderVisualStub.orderRequests, [listRequest([
            "scope": "share", "status_group": "credited", "platform": "taobao",
            "paid_month": "2026-09", "q": submitted,
        ])])
        return result
    }

    private func emptyList(_ conditions: OrderConditions) async throws -> (OrderVisualHost, OrderListController) {
        let page = try fresh(OrderVisualStub.Script())
        let controller = page.orders.listPage(RouteDestination(route: "OrderList")).controller
        XCTAssertEqual(controller.snapshot.phase, .idle)
        controller.restore(conditions)
        await page.showList()
        _ = await page.stable { _, _ in controller.snapshot.phase == .empty }
        XCTAssertTrue(page.orders.listConfig?.controller === controller)
        XCTAssertEqual(controller.snapshot.query.conditions, conditions)
        XCTAssertEqual(controller.snapshot.searchText, submitted)
        return (page, controller)
    }

    private func listRequest(_ query: [String: String]) -> OrderVisualStub.Recorded {
        .init(method: "GET", path: "/v1/orders", query: query)
    }
}

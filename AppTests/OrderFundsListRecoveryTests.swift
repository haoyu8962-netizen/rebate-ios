@testable import Couli
import CouliNetwork
import OrderCore
import Orders
import Router
import XCTest

@MainActor
final class OrderFundsListRecoveryTests: OrderVisualTestCase {
    private func restart(_ host: OrderVisualHost) -> AppOrders {
        let fixture = host.fixture
        let disk = OrderCacheStore(root: host.orders.cache.root)
        return AppOrders(
            network: fixture.network, config: fixture.config, routing: fixture.routing, login: fixture.login,
            cleaner: OrderCacheCleaner(store: disk), defaults: defaults,
            credentialsReadable: { fixture.runner.credentialsReadable }
        )
    }

    func testFundsReselectWhileIdentityUnknownPreventsOldAnchorAfterPageRebuild() async throws {
        try await checkColdStart(reselect: true)
    }

    func testFundsUnknownIdentityWithoutReselectionStillRestoresOldAnchor() async throws {
        try await checkColdStart(reselect: false)
    }

    /// 先保存非首单。冷启动时身份持续未知，在旧页上重选，再让 App 按同一次登录重建。
    /// 直接调用重选入口和恢复回调，排除首次布局、滚动偏移恰好变化带来的干扰。
    private func checkColdStart(reselect: Bool) async throws {
        let host = try fresh(listScript(self: "history"))
        let route = RouteDestination(route: "OrderList")
        let original = host.orders.listPage(route)
        original.controller.start()
        await waitUntil { original.controller.snapshot.phase == .content }
        let first = try XCTUnwrap(original.controller.snapshot.items.first?.orderId)
        XCTAssertNotEqual(first, "C")
        XCTAssertTrue(original.controller.snapshot.items.contains { $0.orderId == "C" })
        XCTAssertTrue(original.recordTop("C"))
        host.orders.sceneEnteredBackground()
        let record = try XCTUnwrap(host.orders.restorer.stored)
        XCTAssertEqual(record.anchor, "C")

        let store = host.fixture.store
        store.failReads(fromNth: 1)
        defer { store.stopFailing() }
        let cold = restart(host)
        let early = cold.listPage(route)
        early.controller.start()
        XCTAssertFalse(early.controller.owner.identityKnown)
        XCTAssertEqual(early.controller.ownerCheck, .unknown)
        if reselect {
            XCTAssertTrue(early.returnToTop())
        }
        XCTAssertEqual(cold.restorer.stored, record, "未知期间不能提前改写上次登录的记录")
        store.stopFailing()
        cold.checkSession()
        let page = cold.listPage(route)
        XCTAssertFalse(page === early)
        XCTAssertEqual(page.controller.owner, original.controller.owner)
        page.controller.start()
        await waitUntil { page.controller.snapshot.phase == .content }
        XCTAssertTrue(page.controller.snapshot.items.contains { $0.orderId == "C" })
        var aligned: [String] = []
        page.nextLoop = { $0() }
        page.restoreStep { aligned.append($0) }
        if reselect {
            XCTAssertTrue(aligned.allSatisfy { $0 == first }, "重选后不能把用户带回旧卡片，实际对齐 \(aligned)")
            XCTAssertTrue(page.anchor.recorded == nil || page.anchor.recorded == first)
            cold.sceneEnteredBackground()
            let next = restart(host)
            let reopened = next.listPage(route)
            XCTAssertTrue(reopened.anchor.target == nil || reopened.anchor.target == first, "重启也不能再恢复旧位置")
        } else {
            XCTAssertEqual(aligned, ["C"], "没有主动重选时仍须恢复到旧卡片")
        }
    }

    /// 与月份菜单共用 OrderMonthOptions 和页面时钟。切平台后留在同一段主线程执行中，第一页响应无法抢先结算。
    func testFundsPlatformFirstPageKeepsKnownMonthRangeAndRejectsAnEarlierMonth() async throws {
        let host = try fresh(listScript(self: "history"))
        let page = host.orders.listPage(RouteDestination(route: "OrderList"))
        let list = page.controller
        defer { list.leave() }
        let now = page.now()
        let expected = ["2026-10", "2026-09"]
        list.start()
        await waitUntil { list.snapshot.phase == .content }
        XCTAssertEqual(list.snapshot.earliestVisibleDate, "2026-09-01")
        XCTAssertEqual(OrderMonthOptions.months(list.snapshot.earliestVisibleDate, nowMs: now), expected)
        let before = OrderVisualStub.orderRequests.count
        let next = try OrderVisualData.change(OrderVisualData.page("history"), ["earliest_visible_date": "2026-08-15"])
        OrderVisualStub.update { $0.pages["self"] = .data(next) }
        XCTAssertTrue(list.setPlatform("jd"))
        let waiting = list.snapshot.query
        XCTAssertEqual(waiting.platform, "jd")
        XCTAssertEqual(list.snapshot.phase, .loading)
        XCTAssertEqual(list.inFlight, 1)
        XCTAssertEqual(OrderMonthOptions.months(list.snapshot.earliestVisibleDate, nowMs: now), expected,
                       "等待同一范围的第一页时，月份不能退回最近十二个月")
        XCTAssertFalse(list.setMonth("2026-08"), "过期菜单事件也不能提交早于已知范围的月份")
        XCTAssertEqual(list.snapshot.query, waiting, "越界选择不得取消在途请求或另开查询轮次")

        await waitUntil { list.inFlight == 0 }
        XCTAssertEqual(
            OrderVisualStub.orderRequests.dropFirst(before).map(\.query),
            [["scope": "self", "platform": "jd"]]
        )
        XCTAssertEqual(OrderMonthOptions.months(list.snapshot.earliestVisibleDate, nowMs: now), expected + ["2026-08"])
        XCTAssertTrue(list.setMonth("2026-08"), "新第一页扩大范围后，最早日期所在月应可提交")
        await waitUntil { list.inFlight == 0 }
        XCTAssertEqual(OrderVisualStub.orderRequests.last?.query,
                       ["scope": "self", "platform": "jd", "paid_month": "2026-08"])
    }
}

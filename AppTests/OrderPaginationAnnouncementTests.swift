@testable import Couli
import Foundation
import OrderCore
import Orders
import UIKit
import XCTest

/// 真滚动触发翻页。同一轮查询内既能连续收到不同页，也可能末次只返回空数组。
@MainActor
final class OrderPaginationAnnouncementTests: OrderPageAnnouncementTestCase {
    func testNextPageWithAnotherCursorThenEmptyFinalPageEachAnnounceOnce() async throws {
        let next = "visual-next-3"
        let (page, config) = try await longList(.offline)
        let controller = config.controller
        let round = controller.snapshot.query.round
        let second = try orders(18...36, next: next)
        OrderVisualStub.update { $0.pages["cursor:" + next] = .data(OrderVisualStub.emptyPage) }
        let before = calls.count
        try await scrollToNext(page)
        await afterDisconnect(before, key: "cursor:" + cursor, reply: .data(second))
        XCTAssertTrue(controller.snapshot.loadingMore)
        XCTAssertEqual(controller.snapshot.items.count, 18)
        try await settled(page)
        XCTAssertEqual(controller.snapshot.query.round, round)
        XCTAssertEqual(controller.snapshot.nextCursor, next)
        XCTAssertEqual(controller.snapshot.items.map(\.orderId), (1...36).map { "LOCAL_\($0)" })
        let secondQuery = ["scope": "self", "cursor": cursor]
        XCTAssertEqual(calls.dropFirst(before).map(\.query), [secondQuery, secondQuery])
        XCTAssertNil(try A11yTree.node("orders.end", in: XCTUnwrap(page.window)))
        await one(updated)

        let retained = controller.snapshot.items
        let middle = calls.count
        try await scrollToNext(page)
        try await settled(page)
        XCTAssertEqual(controller.snapshot.query.round, round)
        XCTAssertEqual(controller.snapshot.items, retained)
        XCTAssertTrue(controller.snapshot.endReached)
        XCTAssertEqual(calls.dropFirst(middle).map(\.query), [["scope": "self", "cursor": next]])
        await one(end)
        try await verifyTail(page, id: "orders.end", text: end)
    }

    func testSearchLastPageAnnouncesOnlyDistinctRetainedCount() async throws {
        let first = try orders(1...18, next: cursor)
        let final = try orders(18...19)
        let (page, config) = try await start(.init(pages: [
            "q:" + query: .data(first), "cursor:" + cursor: .data(final),
        ]), phase: .empty, canvas: .init(height: 667))
        page.submit(query)
        try await settled(page)
        XCTAssertEqual(config.controller.snapshot.query.keyword, query)
        XCTAssertEqual(config.controller.snapshot.items.count, 18)
        let before = calls.count
        A11yPostTap.clear()
        try await scrollToNext(page)
        try await settled(page)
        XCTAssertTrue(config.controller.snapshot.endReached)
        XCTAssertEqual(config.controller.snapshot.items.map(\.orderId), (1...19).map { "LOCAL_\($0)" })
        XCTAssertEqual(calls.dropFirst(before).map(\.query), [["scope": "self", "q": query, "cursor": cursor]])
        let text = "找到 19 笔订单"
        await one(text)
        try await verifyTail(page, id: "orders.searchFound", text: text)
    }

    func testPageFailureInterruptsAndFocusesRetryThenSuccessQueuesOnlyEnd() async throws {
        let (page, config) = try await start(listScript(extra: ["cursor:" + cursor: .error(50001)]),
                                             canvas: .init(height: 1960))
        let window = try XCTUnwrap(page.window)
        let failure = try XCTUnwrap(A11yTree.node("orders.pageError", in: window))
        XCTAssertNotNil(config.controller.snapshot.pageError)
        XCTAssertFalse(failure.label.isEmpty)
        let result = await A11yAudit.waitAnnouncement(containing: failure.label)
        let error = try XCTUnwrap(result)
        XCTAssertFalse(error.queued)
        XCTAssertEqual(A11yPostTap.announcements.count, 1, "失败不应再报列表更新")
        A11yAudit.finishAnnouncement(try XCTUnwrap(error.text))
        await waitUntil("失败读完后定位真实重试按钮", timeout: 9.5) {
            self.focus.focused.contains("orders.pageRetry")
        }
        let before = calls.count
        let retry = try button("orders.pageRetry", on: page)
        let next = try OrderVisualData.page("next_page")
        OrderVisualStub.update { $0.pages["cursor:" + self.cursor] = .data(next) }
        A11yPostTap.clear()
        XCTAssertTrue(A11yTree.activate(retry))
        try await settled(page)
        XCTAssertEqual(calls.dropFirst(before).map(\.query), [["scope": "self", "cursor": cursor]])
        XCTAssertNil(config.controller.snapshot.pageError)
        XCTAssertEqual(config.controller.snapshot.items.last?.orderId, "C_PAGE_2")
        try visible("orders.end", equals: end, page: page)
        await one(end)
    }

    func testPageInFlightSupersededByNewConditionNeverReportsOldEnd() async throws {
        let (page, config) = try await longList(.hold)
        let controller = config.controller
        defer { controller.leave() }
        let round = controller.snapshot.query.round
        try await scrollToNext(page)
        await quietWindow(0.3)
        XCTAssertTrue(controller.snapshot.loadingMore)
        XCTAssertEqual(calls.last?.query["cursor"], cursor)
        silent("翻页挂起")
        OrderVisualStub.update { $0.pages["self"] = .data(OrderVisualStub.emptyPage) }
        XCTAssertTrue(controller.setPlatform("jd"))
        try await settled(page, .empty)
        XCTAssertEqual(controller.snapshot.query.round, round + 1)
        XCTAssertEqual(calls.last?.query, ["scope": "self", "platform": "jd"])
        XCTAssertFalse(controller.snapshot.loadingMore)
        silent("新条件生效不能当成旧翻页成功")
    }

    func testPageCompletesAfterLeavingAndDoesNotSpeakOnRemount() async throws {
        let (page, config) = try await longList(.offline)
        let controller = config.controller
        let before = calls.count
        let last = try orders(19...19)
        try await scrollToNext(page)
        await afterDisconnect(before, key: "cursor:" + cursor, reply: .data(last))
        XCTAssertTrue(controller.snapshot.loadingMore)
        page.close()
        XCTAssertNil(page.window)
        await waitUntil("离页后同一执行器未收到最后一页") {
            controller.inFlight == 0 && controller.snapshot.endReached && !controller.snapshot.loadingMore
        }
        XCTAssertEqual(controller.snapshot.items.last?.orderId, "LOCAL_19")
        XCTAssertEqual(calls.count, before + 2)
        await quietWindow(0.4)
        silent("离页后不能播报")
        await page.remount(page.canvas)
        try await settled(page)
        XCTAssertTrue(page.orders.listConfig?.controller === controller)
        XCTAssertEqual(calls.count, before + 2)
        silent("返回不能补播旧结果")
    }

    private func longList(_ next: OrderVisualStub.Reply) async throws -> (OrderVisualHost, OrderListPageConfig) {
        let data = try orders(1...18, next: cursor)
        let (page, config) = try await start(.init(pages: ["self": .data(data), "cursor:" + cursor: next]),
                                             canvas: .init(height: 667))
        XCTAssertEqual(calls.map(\.query), [["scope": "self"]])
        XCTAssertEqual(config.controller.snapshot.items.count, 18)
        XCTAssertTrue(config.controller.snapshot.canLoadMore)
        silent("首次展示整页")
        return (page, config)
    }

    private func verifyTail(_ page: OrderVisualHost, id: String, text: String) async throws {
        let before = calls
        let window = try XCTUnwrap(page.window)
        let scroll = try XCTUnwrap(OrderListVisualReviewR2Tests.listScrollView(in: window))
        _ = await page.stable { _, _ in
            let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            if abs(scroll.contentOffset.y - bottom) <= 0.5 {
                return true
            }
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: bottom), animated: false)
            window.layoutIfNeeded()
            return false
        }
        try visible(id, equals: text, page: page)
        XCTAssertEqual(calls, before)
        silent("尾行进入可视区不应重复读结算")
    }
}

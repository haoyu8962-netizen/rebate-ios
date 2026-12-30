@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import SwiftUI
import UIKit
import XCTest

/// app-order-list §2、§3。生产订单路由、列表、滚动容器与读屏动作，本机向量和传输替身。
/// 只触发查询与页尾【重试】，不打开订单、不复制单号、不对资金或订单做写操作。
@MainActor
final class OrderListTailTests: OrderVisualTestCase {
    let cursor = "visual-next-2"
    let word = "样例商品"
    let firstIDs = ["A", "B", "M", "C", "J"]
    let date = "2026-09-01"
    let tall = OrderVisualHost.Canvas(height: 1960)

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    func testScrollToLastOrderRequestsNextCursorOnceAndKeepsCardsWithOneSkeleton() async throws {
        let first = try longPage()
        let script = try listScript(self: "list_self_empty", extra: [
            "q:" + word: .data(first), "cursor:" + cursor: .hold,
        ])
        let (page, _) = try await openList(script, canvas: .init(height: 667), waitFor: "orders.empty", images: [])
        let config = try XCTUnwrap(page.orders.listConfig)
        let controller = config.controller
        defer { controller.leave() }
        page.submit(word)
        let top = await page.stable { current, _ in
            controller.snapshot.phase == .content && current.probes["order.card.A"] != nil
        }
        let before = controller.snapshot
        let ids = OrderVisualData.items(first).compactMap { $0["order_id"] as? String }
        XCTAssertEqual(before.items.map(\.orderId), ids)
        XCTAssertEqual(before.nextCursor, cursor)
        XCTAssertTrue(before.canLoadMore)
        XCTAssertEqual(listRequests, [request(), request(keyword: word)])
        let visible = try capture(page, image: XCTUnwrap(top), name: "search-has-next")
        assertNotFinished(visible)
        XCTAssertFalse(visible.contains { $0.id == "orders.loadingMore" })
        let image = try await scrollToBottom(page) {
            controller.snapshot.loadingMore && self.listRequests.count >= 3
        }
        XCTAssertTrue(controller.snapshot.loadingMore)
        XCTAssertEqual(controller.snapshot.items, before.items)
        XCTAssertEqual(controller.snapshot.query.round, before.query.round)
        XCTAssertEqual(controller.snapshot.nextCursor, cursor)
        let loading = try capture(page, image: image, name: "search-loading-next")
        assertNotFinished(loading)
        try assertSkeleton(page, image: image, nodes: loading, lastID: XCTUnwrap(ids.last))
        XCTAssertEqual(listRequests, [request(), request(keyword: word), request(keyword: word, after: cursor)])
    }

    /// 把下一页暂时挡在本机限流闸门前，让旧版一闪而过的「上拉加载更多」有机会稳定出现。
    func testRateLimitedBottomWithAnotherCursorShowsNeitherPullInstructionNorEnd() async throws {
        let first = try longPage()
        let script = try listScript(extra: ["self": .data(first), "cursor:" + cursor: .hold])
        let (page, _) = try await openList(script, canvas: .init(height: 667), images: [])
        let config = try XCTUnwrap(page.orders.listConfig)
        let controller = config.controller
        defer {
            controller.leave()
            controller.gate.reset()
        }
        XCTAssertTrue(controller.snapshot.canLoadMore)
        controller.gate.start(60000)
        let image = try await scrollToBottom(page) { controller.snapshot.blocked }
        let nodes = try capture(page, image: image, name: "next-page-blocked")
        assertNotFinished(nodes)
        XCTAssertEqual(controller.snapshot.nextCursor, cursor)
        XCTAssertFalse(controller.snapshot.loadingMore)
        XCTAssertEqual(listRequests, [request()])
        let last = try XCTUnwrap(controller.snapshot.items.last?.orderId)
        let card = try rect("order.card." + last)
        let hint = try assertRange(nodes, config: config)
        XCTAssertGreaterThanOrEqual(hint.frame.minY, card.maxY)
        let tail = CGRect(x: 0, y: card.maxY, width: image.size.width, height: max(0, hint.frame.minY - card.maxY))
        let lines = CardTextReader.lines(image, region: tail).joined().filter { !$0.isWhitespace }
        XCTAssertFalse(lines.contains("上拉加载更多") || lines.contains("继续加载"))
    }

    func testFailedNextPageAnnouncesAndFocusesRetryThenAppendsOnce() async throws {
        A11yAudit.installTap(self, voiceOver: true)
        let page = try fresh(listScript(extra: ["cursor:" + cursor: .error(50001)]))
        let focus = A11yProbes()
        page.probes.probe = A11yProbes.addingFocus(to: page.probes.probe) { focus.recordFocus($0) }
        await page.showList(tall)
        let failure = await page.stable { host, _ in host.probes["orders.pageError"] != nil }
        let config = try XCTUnwrap(page.orders.listConfig)
        let old = config.controller.snapshot
        XCTAssertEqual(old.phase, .content)
        XCTAssertEqual(old.items.map(\.orderId), firstIDs)
        XCTAssertNotNil(old.pageError)
        XCTAssertEqual(old.nextCursor, cursor)
        XCTAssertEqual(listRequests, [request(), request(after: cursor)])
        let failed = try capture(page, image: XCTUnwrap(failure), name: "page-error")
        assertNotFinished(failed)
        try assertCardOrder(failed, expected: firstIDs)
        let retry = try await focusedRetry(failed, focus: focus, texts: config.texts)
        let next = try OrderVisualData.page("next_page")
        OrderVisualStub.update { $0.pages["cursor:" + self.cursor] = .data(next) }
        XCTAssertTrue(A11yTree.activate(retry), "应从页面的重试按钮重新请求同一游标")
        let image = await page.stable { _, _ in
            let state = config.controller.snapshot
            return state.endReached && !state.loadingMore && state.pageError == nil
        }
        let state = config.controller.snapshot
        XCTAssertEqual(state.query.round, old.query.round)
        XCTAssertEqual(Array(state.items.prefix(old.items.count)), old.items)
        XCTAssertEqual(state.items.map(\.orderId), firstIDs + ["C_PAGE_2"])
        XCTAssertEqual(listRequests, [request(), request(after: cursor), request(after: cursor)])
        let nodes = try capture(page, image: XCTUnwrap(image), name: "page-retry-end")
        try assertCardOrder(nodes, expected: firstIDs + ["C_PAGE_2"])
        try assertFinal(nodes, count: nil, lastID: "C_PAGE_2", config: config, range: false)
    }

    func testOrdinaryEndPrecedesHistoryHintAndUnsubmittedTextIsNotASearch() async throws {
        let (page, _) = try await openList(listScript(self: "history"), canvas: tall, waitFor: "orders.historyHint")
        let config = try XCTUnwrap(page.orders.listConfig)
        config.controller.updateSearchText(word)
        let image = await page.stable()
        let state = config.controller.snapshot
        XCTAssertTrue(state.endReached)
        XCTAssertEqual(state.searchText, word)
        XCTAssertNil(state.query.keyword)
        XCTAssertEqual(state.earliestVisibleDate, date)
        XCTAssertEqual(listRequests, [request()])
        let nodes = try capture(page, image: XCTUnwrap(image), name: "ordinary-end-and-range")
        try assertFinal(nodes, count: nil, lastID: "J", config: config, range: true)
    }

    func testSearchCountsDistinctRetainedOrdersOnlyAfterFinalCursorAndPlacesRangeBelow() async throws {
        let first = try OrderVisualData.page("list_self")
        let duplicate = try XCTUnwrap(OrderVisualData.items(first).first)
        let next = try OrderVisualData.page("next_page")
        let final = OrderVisualData.change(next, [
            "items": [duplicate] + OrderVisualData.items(next), "earliest_visible_date": date,
        ])
        let script = try listScript(self: "list_self_empty", extra: [
            "q:" + word: .data(first), "cursor:" + cursor: .data(final),
        ])
        let (page, _) = try await openList(script, canvas: tall, waitFor: "orders.empty", images: [])
        let config = try XCTUnwrap(page.orders.listConfig)
        page.submit(word)
        let image = await page.stable { _, _ in
            let state = config.controller.snapshot
            return state.endReached && state.query.keyword == self.word && state.items.count == 6
        }
        let state = config.controller.snapshot
        XCTAssertEqual(state.items.map(\.orderId), firstIDs + ["C_PAGE_2"])
        XCTAssertEqual(state.earliestVisibleDate, date)
        XCTAssertEqual(listRequests, [request(), request(keyword: word), request(keyword: word, after: cursor)])
        let nodes = try capture(page, image: XCTUnwrap(image), name: "search-six-distinct-orders")
        try assertCardOrder(nodes, expected: firstIDs + ["C_PAGE_2"])
        try assertFinal(nodes, count: 6, lastID: "C_PAGE_2", config: config, range: true)
    }

    func testEmptyListAndNoSearchMatchesNeverReportEndOrCount() async throws {
        let empty = OrderVisualData.change(OrderVisualStub.emptyPage, ["earliest_visible_date": date])
        let script = try listScript(extra: ["self": .data(empty), "q:" + word: .data(empty)])
        let (page, initial) = try await openList(script, waitFor: "orders.empty", images: [])
        let config = try XCTUnwrap(page.orders.listConfig)
        XCTAssertEqual(config.controller.snapshot.phase, .empty)
        let ordinary = try capture(page, image: initial, name: "empty-ordinary")
        assertNotFinished(ordinary)
        XCTAssertTrue(ordinary.contains { $0.label == config.texts.text("order_list.empty.self.title") })
        try assertRange(ordinary, config: config)
        page.submit(word)
        let result = await page.stable { _, _ in
            let snapshot = config.controller.snapshot
            return snapshot.query.keyword == self.word && snapshot.phase == .empty
        }
        let search = try capture(page, image: XCTUnwrap(result), name: "empty-search")
        assertNotFinished(search)
        XCTAssertTrue(search.contains { $0.label == config.texts.text("order_list.search.none") })
        try assertRange(search, config: config)
        XCTAssertEqual(listRequests, [request(), request(keyword: word)])
    }

    func testOfflineCachedOrdersWithoutCursorNeverClaimFreshEnd() async throws {
        let page = try fresh(listScript(self: "history"))
        try await page.prepareStale(tall)
        let config = try XCTUnwrap(page.orders.listConfig)
        let image = await page.stable { current, _ in
            config.controller.snapshot.phase == .stale && current.probes["orders.pageError"] != nil
        }
        let state = config.controller.snapshot
        XCTAssertEqual(state.staleAt, try OrderVisualData.staleAtMillis())
        XCTAssertEqual(state.items.map(\.orderId), firstIDs)
        XCTAssertNil(state.nextCursor)
        let nodes = try capture(page, image: XCTUnwrap(image), name: "offline-cache")
        assertNotFinished(nodes)
        try assertCardOrder(nodes, expected: firstIDs)
        XCTAssertTrue(nodes.contains { $0.id == "orders.pageRetry" && $0.isButton })
        let network = config.texts.text(OrderErrorAction.networkKey)
        XCTAssertTrue(nodes.contains { $0.id == "orders.pageError" && $0.label == network })
        XCTAssertTrue(listRequests.allSatisfy { $0 == self.request() })
    }
}

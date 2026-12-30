import Combine
@testable import Couli
import CouliNetwork
import Foundation
@testable import OrderCore
import Orders
import Router
import UIKit
import XCTest

/// app-order-list §6 V-3。首屏、自动翻页与金额重试均由原生视图启动，服务端只用内存 URLProtocol。
@MainActor
final class OrderConcurrentReadTests: OrderAmountRetryCase {
    private let cursor = "local-second"
    private let pagePath = "/v1/orders"
    private let keyword = "本机水杯"

    @MainActor
    private struct Pending {
        let order: RetryOrder
        let list: OrderListController
        let paging: Call
        let amount: Attempt
        let initial: OrderListSnapshot
        let sequence: Int
    }

    func testEndAndAmountFailureBothSpeakOnceWhenDeliveredTogether() async throws {
        try await verifyFinalPage(search: false)
    }

    func testDistinctSearchCountAndAmountFailureBothSpeakOnceWhenDeliveredTogether() async throws {
        try await verifyFinalPage(search: true)
    }

    func testBothFailuresHaveTheirOwnTraceAndDoNotAnnounceAnUpdate() async throws {
        let pair = try await beginBoth()
        try await completeTogether(pair, pageFailed: true)
        let state = pair.list.snapshot
        XCTAssertEqual(state.items, pair.initial.items)
        XCTAssertEqual(state.nextCursor, cursor)
        XCTAssertNotNil(state.pageError)
        XCTAssertFalse(state.endReached)
        XCTAssertFalse(elements.contains { $0.id == "orders.end" || $0.id == "orders.searchFound" })
        let failure = try XCTUnwrap(elements.first { $0.id == "orders.pageError" })
        XCTAssertTrue(failure.label.contains("加载失败"))
        XCTAssertTrue(failure.label.contains("PAGE42"))
        XCTAssertFalse(failure.label.contains("6789ab"))
        XCTAssertFalse(probe.focused.contains("orders.pageRetry"))
        try await verifyAnnouncements(queued: [amountFailure()], urgent: failure.label)
        await waitUntil("翻页错误播完后请求聚焦页尾重试") {
            self.probe.focused.contains("orders.pageRetry")
        }
        XCTAssertEqual(probe.focused.filter { $0 == "orders.pageRetry" }.count, 1)
        try await waitForRetry(pair.order.card)
        assertSingle(pair.amount, order: pair.order)
    }

    func testLateSelfPageAndAmountReplyCannotSpeakOverNewShareScope() async throws {
        let pair = try await beginBoth()
        let tabs = try scopeTabs()
        XCTAssertEqual(tabs.selectedSegmentIndex, 0)
        script.on("GET " + pagePath, .hold)
        tabs.selectedSegmentIndex = 1
        tabs.sendActions(for: .valueChanged)
        await waitUntil("新范围查询没有发出") {
            self.pageCalls.count == 3 && self.pageCalls.last.map { WalletStubProtocol.heldIds.contains($0.id) } == true
        }
        let current = try XCTUnwrap(pageCalls.last)
        XCTAssertEqual(current.query, "scope=share")
        XCTAssertEqual(pair.list.snapshot.query.scope, "share")
        XCTAssertGreaterThan(pair.list.snapshot.query.round, pair.initial.query.round)
        XCTAssertFalse(pair.list.snapshot.loadingMore)
        // 取消只标记传输已停止。按两个旧请求号分别放行，不能碰当前范围的响应。
        XCTAssertEqual(WalletStubProtocol.heldIds, [pair.paging.id, pair.amount.request.id, current.id])
        WalletStubProtocol.release(pair.paging.id, with: try pageReply(pair.order))
        WalletStubProtocol.release(pair.amount.request.id, with: try pair.order.repair())
        await canvas.pump()
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "\(A11yPostTap.posts)")
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(current.id))
        let empty = try RetryOrder.json(OrderVisualStub.emptyPage)
        WalletStubProtocol.release(current.id, with: .envelope(code: 0, data: empty, headers: [:]))
        await waitUntil("新范围未完成") { pair.list.inFlight == 0 && pair.list.snapshot.phase == .empty }
        await canvas.pump()
        XCTAssertEqual(pair.list.snapshot.query.scope, "share")
        XCTAssertTrue(pair.list.snapshot.items.isEmpty)
        XCTAssertNil(pair.list.snapshot.toast)
        try await verifyAnnouncements(queued: ["还没有分享订单"])
        XCTAssertEqual(routeIDs, pair.amount.path)
        XCTAssertEqual(copies, 0)
        XCTAssertEqual(calls.count, pair.amount.baseline + 2)
    }

    private func verifyFinalPage(search: Bool) async throws {
        let pair = try await beginBoth(search: search)
        try await completeTogether(pair, pageFailed: false)
        let state = pair.list.snapshot
        XCTAssertNil(state.pageError)
        XCTAssertTrue(state.endReached)
        XCTAssertNil(state.nextCursor)
        XCTAssertEqual(state.items.map(\.orderId), [pair.order.id, pair.order.id + "2"])
        XCTAssertEqual(state.items.first, pair.initial.items.first)
        let expected = search ? "找到 2 笔订单" : "没有更多了"
        let tail = search ? "orders.searchFound" : "orders.end"
        let other = search ? "orders.end" : "orders.searchFound"
        let actual = elements.filter { $0.id == tail && $0.label == expected }
        XCTAssertEqual(actual.count, 1, A11yTree.dump(elements))
        XCTAssertFalse(elements.contains { $0.id == other })
        try await waitForRetry(pair.order.card)
        try await verifyAnnouncements(queued: [expected, amountFailure()])
        XCTAssertFalse(probe.focused.contains("orders.pageRetry"))
        assertSingle(pair.amount, order: pair.order)
    }

    private var pageCalls: [Call] {
        calls.filter { $0.method == "GET" && $0.path == pagePath }
    }

    private func beginBoth(search: Bool = false) async throws -> Pending {
        let order = try RetryOrder()
        let data = try Data(order.listJSON().utf8)
        var first = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        first["items"] = [try XCTUnwrap(OrderVisualData.items(first).first)]
        first["next_cursor"] = cursor
        script.on("GET " + pagePath, .envelope(code: 0, data: try RetryOrder.json(first), headers: [:]), .hold)
        let destination = RouteDestination(route: "OrderList")
        let config = fixture.orders.listPage(destination)
        config.copy = { _ in XCTFail("读屏结果不能触发复制"); return false }
        let list = config.controller
        let word = search ? keyword : nil
        list.restore(OrderConditions(scope: order.scope, keyword: word))
        mount(OrderListRouteView(destination: destination))
        let ready = await canvas.wait { nodes in
            list.snapshot.loadingMore && config.pendingTrack?.inFlight == 0 &&
                self.pageCalls.count == 2 && nodes.contains { $0.id == "orders.loadingMore" } &&
                nodes.contains { $0.isButton && $0.inside(order.card) && $0.label == "重试" }
        }
        XCTAssertTrue(ready, A11yTree.dump(elements))
        let paging = try XCTUnwrap(pageCalls.last)
        var parts = URLComponents()
        parts.percentEncodedQuery = paging.query
        let params = try XCTUnwrap(parts.queryItems)
        XCTAssertEqual(params.first { $0.name == "cursor" }?.value, cursor)
        XCTAssertEqual(params.first { $0.name == "q" }?.value, word)
        XCTAssertEqual(list.snapshot.query.keyword, word)
        XCTAssertEqual(list.snapshot.items.map(\.orderId), [order.id])
        XCTAssertEqual(WalletStubProtocol.heldIds, [paging.id])
        let tap = try await begin(order)
        XCTAssertEqual(list.inFlight, 2)
        XCTAssertTrue(list.snapshot.loadingMore)
        XCTAssertEqual(WalletStubProtocol.heldIds, [paging.id, tap.request.id])
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "两笔尚未完成")
        return Pending(order: order, list: list, paging: paging, amount: tap, initial: list.snapshot,
                       sequence: list.readSequence)
    }

    /// 第 2 页有与首屏同一笔和一笔新订单。实际 URLProtocol 也返回相同数据，避免合成不同的两页。
    private func pageReply(_ order: RetryOrder) throws -> Reply {
        try .envelope(code: 0, data: order.listJSON(), headers: [:])
    }

    private func completeTogether(_ pair: Pending, pageFailed: Bool) async throws {
        let list = pair.list
        let fullPage = try pair.order.listJSON()
        let data = pageFailed ? "{}" : fullPage
        let response = ApiResult.success(data: Data(data.utf8), traceId: "local-page-PAGE42", idempotencyKey: nil)
        let orders = fixture.orders
        XCTAssertNil(orders.identityCheckPassed)
        var delivered = false
        // 先在本笔金额结果通过身份核对、将要写入提示的同一主线程回调内交付第 2 页。
        // 同步处理避免依赖两个异步回调的间隔。直接使用翻页真实的解析、去重和读取序号结算。
        orders.identityCheckPassed = {
            guard !delivered, list.inFlight == 1, WalletStubProtocol.heldIds == [pair.paging.id] else { return }
            delivered = true
            XCTAssertEqual(list.snapshot.query, pair.initial.query)
            XCTAssertTrue(list.snapshot.loadingMore)
            XCTAssertEqual(list.readSequence, pair.sequence)
            list.settleNext(response)
        }
        defer { orders.identityCheckPassed = nil }
        finish(pair.amount, with: .envelope(code: 50001, data: "{}", headers: [:]))
        await waitUntil("金额回包未进入同步交付点") { delivered }
        orders.identityCheckPassed = nil
        XCTAssertTrue(delivered)
        XCTAssertFalse(list.snapshot.loadingMore)
        XCTAssertEqual(list.inFlight, 1)
        // 原传输的占位请求仍须放行。结算过的控制器不得重复追加、重复播报或再发请求。
        let body = #"{"code":0,"msg":"","data":\#(data),"trace_id":"local-page-PAGE42"}"#
        WalletStubProtocol.release(pair.paging.id, with: .http(status: 200, body: body, headers: [:]))
        await waitUntil("成对读取没有结束") { list.inFlight == 0 }
        await canvas.pump()
        XCTAssertEqual(list.snapshot.phase, .content)
        XCTAssertEqual(list.snapshot.query, pair.initial.query)
        XCTAssertEqual(list.readSequence, pair.sequence)
        XCTAssertEqual(pageCalls.count, 2)
        XCTAssertTrue(WalletStubProtocol.heldIds.isEmpty)
        assertSingle(pair.amount, order: pair.order)
    }

    private func amountFailure() throws -> String {
        let texts = try XCTUnwrap(fixture.orders.listConfig?.texts)
        let fields = ["trace6": "6789ab"]
        let body = texts.format("error.50001", fields)
        XCTAssertFalse(body.isEmpty)
        let text = body.contains("6789ab") ? body : body + texts.format(OrderDraftTexts.traceSuffixKey, fields)
        XCTAssertTrue(text.contains("6789ab"))
        return text
    }

    private func verifyAnnouncements(queued: [String], urgent: String? = nil) async throws {
        let expected = queued + [urgent].compactMap(\.self)
        let posts = A11yPostTap.announcements
        XCTAssertEqual(posts.count, expected.count, "\(posts)")
        XCTAssertEqual(posts.filter(\.queued).compactMap(\.text).sorted(), queued.sorted(), "\(posts)")
        XCTAssertEqual(posts.filter { !$0.queued }.compactMap(\.text), [urgent].compactMap(\.self), "\(posts)")
        for post in posts {
            A11yAudit.finishAnnouncement(try XCTUnwrap(post.text))
        }
        await canvas.pump()
        XCTAssertEqual(A11yPostTap.announcements.count, expected.count)
        XCTAssertEqual(A11yPostTap.announcements.compactMap(\.text).sorted(), expected.sorted(),
                       "播报结束通知及轻提示重绘后不得漏报或重报")
    }

    private func scopeTabs() throws -> UISegmentedControl {
        func controls(in view: UIView) -> [UISegmentedControl] {
            ((view as? UISegmentedControl).map { [$0] } ?? []) + view.subviews.flatMap { controls(in: $0) }
        }
        let window = canvas.window
        let tabs = controls(in: window).filter {
            $0.numberOfSegments == 2 && $0.window === window && !$0.isHidden && $0.isEnabled &&
                window.bounds.intersects($0.convert($0.bounds, to: window))
        }
        return try XCTUnwrap(tabs.count == 1 ? tabs.first : nil)
    }
}

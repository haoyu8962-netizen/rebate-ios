@testable import Couli
import Foundation
import OrderCore
import Orders
import Router
import SwiftUI
import UIKit
import XCTest

/// 真实订单页和系统输入框。只激活框内的【清除搜索】，不调用 clearSearch 或播报方法。
/// 用可放行的本机 URLProtocol 固定先后顺序，记录整个动作期间的请求和播报。
@MainActor
final class OrderDraftClearAnnouncementTests: XCTestCase {
    private let suite = "order-draft-clear-" + UUID().uuidString
    private let script = WalletScript()
    private let listKey = "GET /v1/orders"
    private let clearID = "orders.search.clear"
    private let draft = "未提交的水杯"
    private let keyword = "保温杯"
    private let cursor = "draft-last-page"
    private var fixture: OrdersAppFixture!
    private var canvas: A11yCanvas!

    private var calls: [WalletStubProtocol.Recorded] {
        WalletStubProtocol.requests("GET", "/v1/orders")
    }

    private var elements: [A11yNode] {
        A11yTree.elements(canvas.root)
    }

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
        A11yAudit.installTap(self, voiceOver: true)
        WalletStubProtocol.reset()
        script.ok("GET /v1/config", MeSamples.config)
        script.ok("GET /v1/orders/pending-tracks", #"{"items":[]}"#)
        script.install()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        fixture = OrdersAppFixture.make(suiteName: suite, defaults: defaults,
                                        configuration: WalletStubProtocol.configuration())
        let now = try OrderVisualData.nowMillis()
        fixture.orders.clock = { now }
    }

    override func tearDown() async throws {
        canvas?.close()
        canvas = nil
        fixture?.orders.listConfig?.controller.leave()
        fixture = nil
        WalletStubProtocol.reset()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        try await super.tearDown()
    }

    func testClearDraftOnDefaultResultsDoesNotFetchOrAnnounceAnUpdate() async throws {
        let list = try await open()
        XCTAssertEqual(list.snapshot.items.map(\.orderId), ["LOCAL_1"])
        XCTAssertEqual(list.snapshot.successfulRead, list.readSequence)
        try await clearDraftOnly(list)
        XCTAssertTrue(elements.contains { $0.inside("order.card.LOCAL_1") && $0.id == "order.number" })
    }

    func testClearDraftOnSuccessfulEmptyListDoesNotFetchOrAnnounceEmptyAgain() async throws {
        let list = try await open(empty: true)
        XCTAssertEqual(list.snapshot.successfulRead, list.readSequence)
        XCTAssertTrue(elements.contains { $0.isHeader && $0.label == "还没有自购订单" })
        try await clearDraftOnly(list)
        XCTAssertTrue(elements.contains { $0.isHeader && $0.label == "还没有自购订单" })
    }

    func testClearingDraftWhileNextPageIsHeldPreservesItsOneEndAnnouncement() async throws {
        let list = try await open(paging: true)
        let pending = try await heldRequest(count: 2, extra: ["cursor": cursor])
        XCTAssertTrue(list.snapshot.loadingMore)
        XCTAssertEqual(list.snapshot.nextCursor, cursor)
        let round = list.snapshot.query.round
        let sequence = list.readSequence
        try await clearDraftOnly(list)
        XCTAssertTrue(list.snapshot.loadingMore)
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(pending))
        WalletStubProtocol.release(pending, with: try reply(2))
        await settle(list, phase: .content)
        XCTAssertEqual(list.snapshot.items.map(\.orderId), ["LOCAL_1", "LOCAL_2"])
        XCTAssertTrue(list.snapshot.endReached)
        XCTAssertEqual(list.snapshot.query.round, round)
        XCTAssertEqual(list.readSequence, sequence)
        XCTAssertEqual(list.snapshot.successfulRead, sequence)
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(elements.contains { $0.id == "orders.end" && $0.label == "没有更多了" })
        await assertOne("没有更多了")
    }

    func testClearSubmittedKeywordFetchesDefaultResultsAndAnnouncesUpdateOnce() async throws {
        try await clearCommitted(returnEmpty: false)
    }

    func testClearCommittedKeywordWithNewDraftFetchesAndAnnouncesReturnedEmptyTitleOnce() async throws {
        try await clearCommitted(returnEmpty: true)
    }

    private func clearDraftOnly(_ list: OrderListController) async throws {
        let original = list.snapshot
        XCTAssertNil(original.query.keyword)
        XCTAssertTrue(original.searchText.isEmpty)
        let sequence = list.readSequence
        let requests = WalletStubProtocol.requests.map(\.id)
        A11yPostTap.clear()
        try await enter(draft, into: list)
        XCTAssertEqual(list.snapshot.query, original.query)
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "键入草稿不应播报查询结果")
        try await clearButton(list)
        await canvas.pump(0.6)
        XCTAssertEqual(list.snapshot, original, "只清输入，不改查询、结果或翻页状态")
        XCTAssertEqual(list.readSequence, sequence)
        XCTAssertEqual(WalletStubProtocol.requests.map(\.id), requests, "键入和清除草稿不能发请求")
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "草稿不是一次查询 \(A11yPostTap.posts)")
    }

    private func clearCommitted(returnEmpty: Bool) async throws {
        let list = try await open()
        script.on(listKey, try reply(2), .hold)
        try await enter(keyword, into: list)
        XCTAssertTrue(list.submitSearch())
        await settle(list, phase: .content)
        XCTAssertEqual(calls.count, 2)
        try assertQuery(XCTUnwrap(calls.last), extra: ["q": keyword])
        XCTAssertEqual(list.snapshot.items.map(\.orderId), ["LOCAL_2"])
        let submitted = list.snapshot
        XCTAssertEqual(submitted.query.keyword, keyword)
        XCTAssertEqual(submitted.searchText, keyword)
        let sequence = list.readSequence
        A11yPostTap.clear()
        if returnEmpty {
            // 编辑中的草稿和上次已提交的词不同，点清除仍然要撤销已生效的搜索。
            let field = try XCTUnwrap(inputField(in: canvas.window))
            XCTAssertTrue(field.isFirstResponder || field.becomeFirstResponder())
            field.insertText("新")
            await canvas.pump()
            XCTAssertNotEqual(list.snapshot.searchText, keyword)
            XCTAssertEqual(list.snapshot.query.keyword, keyword)
        }
        try await clearButton(list)
        let pending = try await heldRequest(count: 3, extra: [:])
        XCTAssertNil(list.snapshot.query.keyword)
        XCTAssertEqual(list.snapshot.query.round, submitted.query.round + 1)
        XCTAssertEqual(list.readSequence, sequence + 1)
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "尚未回包就播报了完成 \(A11yPostTap.posts)")
        WalletStubProtocol.release(pending, with: try reply(returnEmpty ? nil : 3))
        await settle(list, phase: returnEmpty ? .empty : .content)
        XCTAssertEqual(list.snapshot.items.map(\.orderId), returnEmpty ? [] : ["LOCAL_3"])
        XCTAssertEqual(list.snapshot.successfulRead, sequence + 1)
        XCTAssertEqual(calls.count, 3)
        if returnEmpty {
            XCTAssertTrue(elements.contains { $0.isHeader && $0.label == "还没有自购订单" })
        }
        await assertOne(returnEmpty ? "还没有自购订单" : "订单列表已更新")
    }

    private func open(empty: Bool = false, paging: Bool = false) async throws -> OrderListController {
        script.on(listKey, try reply(empty ? nil : 1, next: paging ? cursor : nil), .hold)
        let destination = RouteDestination(route: "OrderList")
        let page = fixture.orders.listPage(destination)
        canvas = A11yCanvas(AnyView(OrderListRouteView(destination: destination).environmentObject(fixture.orders)),
                            width: 390, height: 1260)
        let list = page.controller
        let ready = await canvas.wait { _ in
            list.snapshot.phase == (empty ? .empty : .content) && list.snapshot.loadingMore == paging &&
                page.pendingTrack?.inFlight == 0
        }
        XCTAssertTrue(ready, A11yTree.dump(elements))
        await canvas.pump()
        XCTAssertEqual(calls.count, paging ? 2 : 1)
        try assertQuery(XCTUnwrap(calls.first), extra: [:])
        XCTAssertTrue(list.snapshot.query.isDefaultView)
        return list
    }

    private func enter(_ text: String, into list: OrderListController) async throws {
        XCTAssertTrue(try A11yTree.activate(button("orders.searchToggle")))
        let ready = await canvas.wait { _ in self.inputField(in: self.canvas.window) != nil }
        XCTAssertTrue(ready, A11yTree.dump(elements))
        let field = try XCTUnwrap(inputField(in: canvas.window))
        XCTAssertTrue(field.isFirstResponder || field.becomeFirstResponder())
        field.insertText(text)
        let typed = await canvas.wait { nodes in
            list.snapshot.searchText == text && nodes.contains { $0.isButton && $0.id == self.clearID }
        }
        XCTAssertTrue(typed, A11yTree.dump(elements))
        XCTAssertEqual(field.text, text)
        canvas.window.endEditing(true)
        await canvas.pump()
    }

    private func clearButton(_ list: OrderListController) async throws {
        let clear = try button(clearID)
        XCTAssertEqual(clear.label, "清除搜索")
        XCTAssertTrue(A11yTree.activate(clear))
        let cleared = await canvas.wait { nodes in
            list.snapshot.searchText.isEmpty && !nodes.contains { $0.id == self.clearID && $0.isButton }
        }
        XCTAssertTrue(cleared, A11yTree.dump(elements))
        XCTAssertTrue(list.snapshot.searchText.isEmpty)
        XCTAssertTrue(inputField(in: canvas.window)?.text?.isEmpty == true)
    }

    private func inputField(in view: UIView) -> UITextField? {
        if let field = view as? UITextField, field.window === canvas.window, !field.isHidden {
            return field
        }
        for child in view.subviews {
            if let found = inputField(in: child) {
                return found
            }
        }
        return nil
    }

    private func button(_ id: String) throws -> A11yNode {
        let matches = elements.filter { $0.id == id && $0.isButton }
        let node = try XCTUnwrap(matches.count == 1 ? matches.first : nil, "\(id) \(A11yTree.dump(elements))")
        XCTAssertFalse(node.traits.contains(.notEnabled))
        XCTAssertTrue(node.frame.intersects(canvas.window.bounds))
        return node
    }

    private func heldRequest(count: Int, extra: [String: String]) async throws -> Int {
        await waitUntil("目标 GET 没有挂起") {
            self.calls.count == count && self.calls.last.map { WalletStubProtocol.heldIds.contains($0.id) } == true
        }
        let call = try XCTUnwrap(calls.last)
        XCTAssertEqual(calls.count, count)
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(call.id))
        try assertQuery(call, extra: extra)
        return call.id
    }

    private func assertQuery(_ call: WalletStubProtocol.Recorded, extra: [String: String]) throws {
        var parts = URLComponents()
        parts.percentEncodedQuery = call.query
        let items = try XCTUnwrap(parts.queryItems)
        let expected = extra.merging(["scope": "self"]) { _, scope in scope }
        XCTAssertEqual(items.count, expected.count)
        for (name, value) in expected {
            XCTAssertTrue(items.contains(URLQueryItem(name: name, value: value)), call.query)
        }
    }

    private func settle(_ list: OrderListController, phase: OrderListPhase) async {
        await waitUntil("订单实际读取未结算") {
            let state = list.snapshot
            return list.inFlight == 0 && state.phase == phase && !state.loadingMore && !state.refreshing
        }
        await canvas.pump()
    }

    private func assertOne(_ message: String) async {
        let posts = A11yPostTap.announcements
        XCTAssertEqual(posts.count, 1, "\(posts)")
        XCTAssertEqual(posts.first?.text, message)
        XCTAssertEqual(posts.first?.queued, true)
        A11yAudit.finishAnnouncement(message)
        await canvas.pump()
        XCTAssertEqual(A11yPostTap.announcements.map(\.text), [message])
    }

    private func reply(_ index: Int?, next: String? = nil) throws -> WalletStubProtocol.Reply {
        var data = OrderVisualStub.emptyPage
        if let index {
            let sample = try XCTUnwrap(OrderVisualData.items(OrderVisualData.statusPage("PAID")).first)
            data["items"] = [OrderVisualData.change(sample, [
                "order_id": "LOCAL_\(index)", "order_no": "374123456789012340\(index)",
                "title": "保温杯\(index)", "image_url": NSNull(),
            ])]
        }
        if let next {
            data["next_cursor"] = next
        }
        let bytes = try JSONSerialization.data(withJSONObject: data)
        return try .envelope(code: 0, data: XCTUnwrap(String(data: bytes, encoding: .utf8)), headers: [:])
    }
}

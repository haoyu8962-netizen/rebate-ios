import ClientCore
@testable import Couli
import CouliNetwork
import Foundation
import OrderCore
import Orders
import Session
import UIKit
import XCTest

/// 首次自动进入、明确请求第一页及刷新。只核 UIAccessibility 的实际发出，不把读屏名称当作播报。
@MainActor
final class OrderPageAnnouncementTests: OrderPageAnnouncementTestCase {
    func testInitialDisplayAndRemountDoNotCompeteWithScreenReading() async throws {
        let (page, config) = try await start(.init(pages: ["self": .data(orders(1...1))]))
        XCTAssertEqual(config.controller.snapshot.items.map(\.orderId), ["LOCAL_1"])
        try visible("orders.end", equals: end, page: page)
        silent("首次进入已有屏幕朗读")
        let before = calls
        await page.remount(page.canvas)
        try await settled(page)
        XCTAssertEqual(calls, before)
        silent("仅重挂不能重新播报")
    }

    func testFirstPageRetryWaitsForSuccessAndQueuesJustOneUpdate() async throws {
        let (page, config) = try await start(.init(pages: ["self": .error(50001)]), phase: .error)
        let title = config.texts.text("state.load_failed.title")
        let error = await A11yAudit.waitAnnouncement(containing: title)
        let post = try XCTUnwrap(error)
        XCTAssertFalse(post.queued)
        A11yAudit.finishAnnouncement(try XCTUnwrap(post.text))
        await settle()
        let retry = config.texts.text("state.retry")
        let matches = try A11yTree.elements(XCTUnwrap(page.window)).filter { $0.isButton && $0.label == retry }
        XCTAssertEqual(matches.count, 1)
        let button = try XCTUnwrap(matches.first)
        let prior = calls.count
        let newest = try orders(2...2)
        OrderVisualStub.update { $0.pages["self"] = .offline }
        A11yPostTap.clear()
        XCTAssertTrue(A11yTree.activate(button))
        await afterDisconnect(prior, key: "self", reply: .data(newest))
        XCTAssertEqual(config.controller.snapshot.phase, .loading)
        try await settled(page)
        XCTAssertEqual(config.controller.snapshot.items.map(\.orderId), ["LOCAL_2"])
        XCTAssertEqual(calls.dropFirst(prior).map(\.query), [["scope": "self"], ["scope": "self"]])
        await one(updated)
    }

    func testClearingARealSearchOrFilterQueuesOneUpdateForEachFinishedRequest() async throws {
        let (page, config) = try await start(.init(), phase: .empty)
        let controller = config.controller
        page.submit(query)
        try await settled(page, .empty)
        XCTAssertEqual(controller.snapshot.query.keyword, query)
        let first = try orders(1...1)
        OrderVisualStub.update { $0.pages["self"] = .data(first) }
        let clear = try button("orders.empty.clearSearch", on: page)
        A11yPostTap.clear()
        let before = calls.count
        XCTAssertTrue(A11yTree.activate(clear))
        try await settled(page)
        XCTAssertNil(controller.snapshot.query.keyword)
        XCTAssertEqual(calls.dropFirst(before).map(\.query), [["scope": "self"]])
        await one(updated)

        OrderVisualStub.update { $0.pages["self"] = .data(OrderVisualStub.emptyPage) }
        XCTAssertTrue(controller.setPlatform("jd"))
        try await settled(page, .empty)
        XCTAssertEqual(controller.snapshot.query.platform, "jd")
        let reset = try button("orders.empty.clearFilters", on: page)
        OrderVisualStub.update { $0.pages["self"] = .data(first) }
        A11yPostTap.clear()
        let previous = calls.count
        XCTAssertTrue(A11yTree.activate(reset))
        try await settled(page)
        XCTAssertFalse(controller.snapshot.query.hasFilters)
        XCTAssertEqual(calls.dropFirst(previous).map(\.query), [["scope": "self"]])
        await one(updated)
    }

    func testRepeatedRefreshWithIdenticalItemsThenEmptyUsesOnlyCurrentResult() async throws {
        let first = try orders(7...7)
        let (page, config) = try await start(.init(pages: ["self": .data(first)]))
        let controller = config.controller
        silent("未主动刷新")
        for empty in [false, true] {
            let before = controller.snapshot
            let previous = calls.count
            OrderVisualStub.update { $0.pages["self"] = .offline }
            let task = try beginRefresh(page, controller: controller)
            defer { task?.cancel() }
            await afterDisconnect(previous, key: "self", reply: .data(empty ? OrderVisualStub.emptyPage : first))
            XCTAssertTrue(controller.snapshot.refreshing)
            XCTAssertEqual(controller.snapshot.items, before.items)
            try await settled(page, empty ? .empty : .content)
            await task?.value
            XCTAssertEqual(controller.snapshot.query.round, before.query.round + 1)
            XCTAssertEqual(calls.dropFirst(previous).map(\.query), [["scope": "self"], ["scope": "self"]])
            if empty {
                let title = config.texts.text("order_list.empty.self.title")
                let nodes = try A11yTree.elements(XCTUnwrap(page.window))
                XCTAssertTrue(nodes.contains { $0.isHeader && $0.label == title })
                await one(title)
            } else {
                XCTAssertEqual(controller.snapshot.items, before.items)
                await one(updated)
            }
        }
    }

    func testFirstRequestReplacedByAnotherScopeCannotSpeakForThatScope() async throws {
        let (page, config) = try await clearingSearchInFlight()
        let oldRound = config.controller.snapshot.query.round
        XCTAssertTrue(config.controller.setScope("share"))
        try await settled(page, .empty)
        XCTAssertEqual(config.controller.snapshot.query.scope, "share")
        XCTAssertEqual(config.controller.snapshot.query.round, oldRound + 1)
        XCTAssertEqual(calls.last?.query, ["scope": "share"])
        silent("新条件结束不能冒用上轮清除操作")
    }

    func testFirstRequestLosesItsAnnouncementWhenTheAccountChanges() async throws {
        let (page, config) = try await clearingSearchInFlight()
        let fixture = page.fixture
        XCTAssertEqual(config.controller.owner.account, "user-a")
        OrderVisualStub.update { $0.pages["self"] = .data(OrderVisualStub.emptyPage) }
        fixture.network.client.signOut()
        try fixture.tokens.save(access: "at-b", refresh: "rt-b", scope: "full", account: "user-b")
        fixture.orders.checkSession()
        await waitUntil("B 会话未重新装配") {
            fixture.orders.listConfig?.controller.owner.account == "user-b"
        }
        try await settled(page, .empty)
        XCTAssertTrue(config.controller.isLeft)
        XCTAssertFalse(config.controller === fixture.orders.listConfig?.controller)
        silent("A 的加载结果不能跨账号播报")
    }

    private func clearingSearchInFlight() async throws -> (OrderVisualHost, OrderListPageConfig) {
        let (page, config) = try await start(.init(), phase: .empty)
        page.submit(query)
        try await settled(page, .empty)
        let clear = try button("orders.empty.clearSearch", on: page)
        let before = calls.count
        OrderVisualStub.update { $0.pages["self"] = .hold }
        A11yPostTap.clear()
        XCTAssertTrue(A11yTree.activate(clear))
        await waitUntil("清除后未开始首屏请求") { self.calls.count > before }
        XCTAssertEqual(config.controller.snapshot.phase, .loading)
        XCTAssertNil(config.controller.snapshot.query.keyword)
        await quietWindow(0.2)
        silent("清除后请求仍在途")
        return (page, config)
    }
}

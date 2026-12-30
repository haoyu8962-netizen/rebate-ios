@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import UIKit
import XCTest

/// 断网冷启后的订单列表。真实缓存、页面、读屏按钮与生产网络重试策略，只向 OrderVisualStub 发请求。
@MainActor
final class OrderStaleRetryAnnouncementTests: OrderVisualTestCase {
    private let bannerRetry = "orders.stale.retry"
    private let tailRetry = "orders.pageRetry"

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
        A11yAudit.installTap(self, voiceOver: true)
    }

    func testOfflineRetryAnnouncesOneFailurePerTapEvenWhenTheSameCacheRemains() async throws {
        let (page, config) = try await cachedList()
        let controller = config.controller
        let cached = controller.snapshot
        let timestamp = try XCTUnwrap(cached.staleAt)
        let time = CouliFormat.timeListPast(epochMillis: timestamp, nowEpochMillis: config.now())
        let banner = config.texts.format(OrderErrorAction.staleKey, ["time": time])
        let failure = config.texts.text(OrderErrorAction.networkKey)
        XCTAssertTrue(banner.contains(time))
        XCTAssertFalse(failure.isEmpty)
        XCTAssertEqual(page.probes["orders.stale.text"]?.text, banner)
        XCTAssertEqual(try A11yTree.node("orders.pageError", in: XCTUnwrap(page.window))?.label, failure)

        // 第二次仍是相同的错误、时间及卡片，不能靠文案发生变化才播报。
        for _ in 0..<2 {
            let attempt = try tapBanner(page, controller)
            try await settled(page, controller, attempt, phase: .stale, transmissions: 2)
            XCTAssertEqual(controller.snapshot.items, cached.items)
            XCTAssertEqual(controller.snapshot.staleAt, timestamp)
            XCTAssertEqual(page.probes["orders.stale.text"]?.text, banner)
            try await checkOneResult([banner, failure])
            for id in [bannerRetry, tailRetry] {
                XCTAssertFalse(try button(id, on: page).traits.contains(.notEnabled))
            }
        }
    }

    func testRecoveryAnnouncesOnlyTheUpdatedListWithoutOrderNumbersOrAmounts() async throws {
        let (page, config) = try await cachedList()
        let data = try OrderVisualData.page("list_self")
        let replacement = try XCTUnwrap(OrderVisualData.items(data).first { $0["order_id"] as? String == "C" })
        let latest = OrderVisualData.change(data, ["items": [replacement], "next_cursor": NSNull()])
        online(.data(latest))
        let attempt = try tapBanner(page, config.controller)
        try await settled(page, config.controller, attempt, phase: .content)
        XCTAssertEqual(config.controller.snapshot.items.map(\.orderId), ["C"])
        XCTAssertNotNil(page.probes["order.card.C"])
        XCTAssertNil(page.probes["order.card.A"])
        try await checkOneResult(["订单列表已更新"])
    }

    func testRecoveryWithNoOrdersAnnouncesTheVisibleEmptyTitleOnce() async throws {
        let (page, config) = try await cachedList()
        online(.data(OrderVisualStub.emptyPage))
        let attempt = try tapBanner(page, config.controller)
        try await settled(page, config.controller, attempt, phase: .empty)
        XCTAssertTrue(config.controller.snapshot.items.isEmpty)
        let title = config.texts.text("order_list.empty.self.title")
        XCTAssertFalse(title.isEmpty)
        let nodes = try A11yTree.elements(XCTUnwrap(page.window))
        XCTAssertTrue(nodes.contains { $0.isHeader && $0.label == title }, A11yTree.dump(nodes))
        try await checkOneResult([title])
    }

    func testBothRetryButtonsAreDisabledUntilTheSingleRequestSettles() async throws {
        let (page, config) = try await cachedList()
        let controller = config.controller
        online(.hold)
        defer { controller.leave() }
        let attempt = try tapBanner(page, controller)
        await waitForRequest(attempt, controller)
        await settle()
        for id in [bannerRetry, tailRetry] {
            let retry = try button(id, on: page)
            XCTAssertTrue(retry.traits.contains(.notEnabled), "\(id) 在途仍可点")
            A11yTree.activate(retry)
        }
        await quietWindow(0.4)
        XCTAssertTrue(controller.snapshot.refreshing)
        XCTAssertEqual(controller.snapshot.query.round, attempt.round + 1)
        XCTAssertEqual(controller.snapshot.items, attempt.items)
        XCTAssertEqual(OrderVisualStub.orderRequests, attempt.before + [firstPage("self")])
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "请求未结算就播报了 \(A11yPostTap.posts)")
    }

    func testSwitchingScopeDuringRetryDoesNotAnnounceTheAbandonedResult() async throws {
        let (page, config) = try await cachedList()
        let controller = config.controller
        online(.hold)
        let attempt = try tapBanner(page, controller)
        await waitForRequest(attempt, controller)
        await settle()
        OrderVisualStub.update { $0.pages["share"] = .data(OrderVisualStub.emptyPage) }
        XCTAssertTrue(controller.setScope("share"))
        _ = await page.stable { _, _ in
            controller.snapshot.phase == .empty && controller.snapshot.query.scope == "share"
        }
        XCTAssertFalse(controller.snapshot.refreshing)
        XCTAssertEqual(controller.snapshot.query.round, attempt.round + 2)
        XCTAssertEqual(OrderVisualStub.orderRequests, attempt.before + [firstPage("self"), firstPage("share")])
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "切换子页不能把新页结果算成旧重试 \(A11yPostTap.posts)")
    }

    func testRetrySettlingOffscreenDoesNotAnnounceOnTheDepartedList() async throws {
        let (page, config) = try await cachedList()
        let controller = config.controller
        let attempt = try tapBanner(page, controller)
        await waitForRequest(attempt, controller)
        // 列表由 AppOrders 长持有。移走页面后让同一执行器真正完成断网重试。
        page.close()
        XCTAssertNil(page.window)
        await waitUntil("离页后的请求未结算") { !controller.snapshot.refreshing && controller.inFlight == 0 }
        await quietWindow(0.4)
        XCTAssertEqual(OrderVisualStub.orderRequests, attempt.before + [firstPage("self"), firstPage("self")])
        XCTAssertEqual(controller.snapshot.phase, .stale)
        XCTAssertEqual(controller.snapshot.query.round, attempt.round + 1)
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "已离开页面 \(A11yPostTap.posts)")
    }

    private struct Attempt {
        let round: Int
        let items: [OrderSummary]
        let before: [OrderVisualStub.Recorded]
    }

    private func cachedList() async throws -> (OrderVisualHost, OrderListPageConfig) {
        let page = try fresh(listScript())
        try await page.prepareStale(.init(height: 1740))
        let config = try XCTUnwrap(page.orders.listConfig)
        _ = await page.stable { host, _ in
            config.controller.snapshot.phase == .stale && host.probes["orders.stale.text"] != nil
                && host.probes["orders.pageError"] != nil
        }
        XCTAssertEqual(config.controller.snapshot.staleAt, try OrderVisualData.staleAtMillis())
        XCTAssertEqual(config.controller.snapshot.items.first?.orderId, "A")
        XCTAssertFalse(config.controller.snapshot.refreshing)
        XCTAssertFalse(try button(tailRetry, on: page).traits.contains(.notEnabled))
        // 冷启自带的页尾错误先播完，和用户点重试后的结果分开计数。
        for text in A11yPostTap.announcements.compactMap(\.text) {
            A11yAudit.finishAnnouncement(text)
        }
        await settle()
        return (page, config)
    }

    private func online(_ reply: OrderVisualStub.Reply) {
        OrderVisualStub.update {
            $0.offline = false
            $0.pages["self"] = reply
        }
    }

    private func firstPage(_ scope: String) -> OrderVisualStub.Recorded {
        .init(method: "GET", path: "/v1/orders", query: ["scope": scope])
    }

    private func button(_ id: String, on page: OrderVisualHost) throws -> A11yNode {
        let nodes = try A11yTree.elements(XCTUnwrap(page.window))
        let matches = nodes.filter { $0.id == id && $0.isButton }
        XCTAssertEqual(matches.count, 1, "需要一个 \(id) 按钮\n\(A11yTree.dump(nodes))")
        return try XCTUnwrap(matches.first)
    }

    private func tapBanner(_ page: OrderVisualHost, _ controller: OrderListController) throws -> Attempt {
        let retry = try button(bannerRetry, on: page)
        XCTAssertFalse(retry.traits.contains(.notEnabled))
        XCTAssertTrue(try XCTUnwrap(page.window).bounds.intersects(retry.frame))
        let state = controller.snapshot
        let attempt = Attempt(round: state.query.round, items: state.items, before: OrderVisualStub.orderRequests)
        A11yPostTap.clear()
        XCTAssertTrue(A11yTree.activate(retry))
        return attempt
    }

    private func waitForRequest(_ attempt: Attempt, _ controller: OrderListController) async {
        await waitUntil("未发出重试请求") { OrderVisualStub.orderRequests.count > attempt.before.count }
        XCTAssertTrue(controller.snapshot.refreshing)
        XCTAssertEqual(controller.snapshot.query.round, attempt.round + 1)
        XCTAssertEqual(OrderVisualStub.orderRequests, attempt.before + [firstPage("self")])
    }

    private func settled(_ page: OrderVisualHost, _ controller: OrderListController, _ attempt: Attempt,
                         phase: OrderListPhase, transmissions: Int = 1) async throws {
        _ = await page.stable { _, _ in
            let state = controller.snapshot
            return state.query.round > attempt.round && !state.refreshing && state.phase == phase
        }
        XCTAssertEqual(controller.snapshot.query.round, attempt.round + 1)
        // 读请求断连时网络层自动重试一次。两次传输仍只是一轮，成功响应只发一个 GET。
        let expected = Array(repeating: firstPage("self"), count: transmissions)
        XCTAssertEqual(OrderVisualStub.orderRequests, attempt.before + expected)
        if phase != .stale {
            XCTAssertNil(controller.snapshot.staleAt)
            XCTAssertNil(try A11yTree.node(bannerRetry, in: XCTUnwrap(page.window)))
        }
    }

    private func checkOneResult(_ allowed: [String]) async throws {
        let post = try XCTUnwrap(A11yPostTap.announcements.first, "重试完成后缺少播报 \(A11yPostTap.posts)")
        let text = try XCTUnwrap(post.text)
        XCTAssertTrue(allowed.contains(text), "只能读本次结果，不能附带单号或金额 \(A11yPostTap.posts)")
        A11yAudit.finishAnnouncement(text)
        await quietWindow(0.4)
        XCTAssertEqual(A11yPostTap.announcements.count, 1, "同一次结算重复播报 \(A11yPostTap.posts)")
    }
}

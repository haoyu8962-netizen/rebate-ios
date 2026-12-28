@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import UIKit
import XCTest

/// 真正成功的空第一页也会进缓存。跨帧重试时，空数组不应让原缓存及本次播报资格提前失效。
@MainActor
final class OrderEmptyCacheRetryAnnouncementTests: OrderVisualTestCase {
    private let bannerRetry = "orders.stale.retry"
    private let tailRetry = "orders.pageRetry"
    private let firstPage = OrderVisualStub.Recorded(method: "GET", path: "/v1/orders", query: ["scope": "self"])

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
        A11yAudit.installTap(self, voiceOver: true)
    }

    func testEmptyCacheSurvivesPendingRetryAndBothButtonsRejectAnotherTap() async throws {
        let (page, config) = try await coldEmptyCache()
        let controller = config.controller
        defer { controller.leave() }
        let before = OrderVisualStub.orderRequests
        let cached = controller.snapshot
        let banner = try XCTUnwrap(page.probes["orders.stale.text"]?.text)
        OrderVisualStub.update {
            $0.offline = false
            $0.pages["self"] = .hold
        }
        try await tapBanner(page)
        // 持续挂住，等界面重绘后再核对，避免只观察到上一次渲染的按钮。
        await quietWindow(0.25)
        let nodes = try A11yTree.elements(XCTUnwrap(page.window))
        XCTAssertEqual(controller.snapshot.phase, .stale)
        XCTAssertEqual(controller.snapshot.staleAt, cached.staleAt)
        XCTAssertTrue(controller.snapshot.items.isEmpty)
        XCTAssertTrue(controller.snapshot.refreshing)
        XCTAssertEqual(controller.inFlight, 1)
        XCTAssertEqual(page.probes["orders.stale.text"]?.text, banner)
        XCTAssertTrue(nodes.contains { $0.label == banner })
        for id in [bannerRetry, tailRetry] {
            let matches = nodes.filter { $0.id == id && $0.isButton }
            XCTAssertEqual(matches.count, 1, "\(id) 在途消失")
            for node in matches {
                XCTAssertTrue(node.traits.contains(.notEnabled), "\(id) 在途仍可点击")
                A11yTree.activate(node)
            }
        }
        XCTAssertFalse(controller.retryPage())
        await settle()
        XCTAssertTrue(controller.snapshot.refreshing)
        XCTAssertEqual(controller.snapshot.query.round, cached.query.round + 1)
        XCTAssertEqual(OrderVisualStub.orderRequests, before + [firstPage])
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "在途提前播报 \(A11yPostTap.posts)")
    }

    func testSlowRecoveryFromEmptyCacheToOrdersAnnouncesOnlyTheUpdate() async throws {
        let (page, config) = try await coldEmptyCache()
        let source = try OrderVisualData.page("list_self")
        let item = try XCTUnwrap(OrderVisualData.items(source).first { $0["order_id"] as? String == "A" })
        let latest = OrderVisualData.change(source, ["items": [item], "next_cursor": NSNull()])
        try await retryAfterDisconnect(page, config, reply: .data(latest), phase: .content)
        XCTAssertEqual(config.controller.snapshot.items.map(\.orderId), ["A"])
        XCTAssertNotNil(page.probes["order.card.A"])
        try await assertSingleResult(["订单列表已更新"])
    }

    func testSlowRecoveryFromEmptyCacheToEmptyPageAnnouncesTheVisibleTitleOnce() async throws {
        let (page, config) = try await coldEmptyCache()
        try await retryAfterDisconnect(page, config, reply: .data(OrderVisualStub.emptyPage), phase: .empty)
        XCTAssertTrue(config.controller.snapshot.items.isEmpty)
        let title = config.texts.text("order_list.empty.self.title")
        XCTAssertFalse(title.isEmpty)
        let nodes = try A11yTree.elements(XCTUnwrap(page.window))
        XCTAssertTrue(nodes.contains { $0.isHeader && $0.label == title })
        try await assertSingleResult([title])
    }

    func testStillOfflineWithEmptyCacheAnnouncesFailureOnlyOnceAndPreservesTimestamp() async throws {
        let (page, config) = try await coldEmptyCache()
        let timestamp = try XCTUnwrap(config.controller.snapshot.staleAt)
        let time = CouliFormat.timeListPast(epochMillis: timestamp, nowEpochMillis: config.now())
        let banner = config.texts.format(OrderErrorAction.staleKey, ["time": time])
        let failure = config.texts.text(OrderErrorAction.networkKey)
        XCTAssertTrue(banner.contains(time))
        XCTAssertFalse(failure.isEmpty)
        try await retryAfterDisconnect(page, config, reply: .offline, phase: .stale)
        XCTAssertTrue(config.controller.snapshot.items.isEmpty)
        XCTAssertEqual(config.controller.snapshot.staleAt, timestamp)
        XCTAssertEqual(page.probes["orders.stale.text"]?.text, banner)
        try await assertSingleResult([banner, failure])
    }

    /// 原 prepareStale 要求首次进入 .content。这里同样经生产列表请求、落盘、销毁旧执行器和断网重开，首次等待 .empty。
    private func coldEmptyCache() async throws -> (OrderVisualHost, OrderListPageConfig) {
        let page = try fresh(OrderVisualStub.Script(pages: ["self": .data(OrderVisualStub.emptyPage)]))
        let cachedAt = try OrderVisualData.staleAtMillis()
        let now = try OrderVisualData.nowMillis()
        let canvas = OrderVisualHost.Canvas(height: 1740)
        page.orders.clock = { cachedAt }
        await page.showList(canvas)
        let initial = try XCTUnwrap(page.orders.listConfig?.controller)
        _ = await page.stable { _, _ in initial.snapshot.phase == .empty }
        XCTAssertEqual(OrderVisualStub.orderRequests, [firstPage])
        let owner = initial.owner
        let cached = try XCTUnwrap(page.orders.cache.readList(
            account: owner.account, loginEpoch: owner.loginEpoch, scope: "self"
        ))
        XCTAssertTrue(cached.data.items.isEmpty)
        XCTAssertEqual(cached.fetchedAt, cachedAt)

        OrderVisualStub.update { $0.offline = true }
        page.orders.clock = { now }
        page.orders.clearDisplays()
        await page.showList(canvas)
        let config = try XCTUnwrap(page.orders.listConfig)
        XCTAssertFalse(initial === config.controller)
        XCTAssertTrue(initial.isLeft)
        _ = await page.stable { host, _ in
            config.controller.snapshot.phase == .stale && host.probes["orders.stale.text"] != nil
                && host.probes["orders.pageError"] != nil
        }
        XCTAssertTrue(config.controller.snapshot.items.isEmpty)
        XCTAssertEqual(config.controller.snapshot.staleAt, cachedAt)
        XCTAssertFalse(config.controller.snapshot.refreshing)
        XCTAssertEqual(OrderVisualStub.orderRequests, [firstPage, firstPage, firstPage])
        for message in A11yPostTap.announcements.compactMap(\.text) {
            A11yAudit.finishAnnouncement(message)
        }
        await settle()
        return (page, config)
    }

    private func tapBanner(_ page: OrderVisualHost) async throws {
        let nodes = try A11yTree.elements(XCTUnwrap(page.window))
        let matches = nodes.filter { $0.id == bannerRetry && $0.isButton }
        XCTAssertEqual(matches.count, 1)
        let button = try XCTUnwrap(matches.first)
        XCTAssertFalse(button.traits.contains(.notEnabled))
        let before = OrderVisualStub.orderRequests.count
        A11yPostTap.clear()
        XCTAssertTrue(A11yTree.activate(button))
        await waitUntil("点击横幅未发出首屏重试") { OrderVisualStub.orderRequests.count > before }
    }

    /// 首次传输断连，使用 GET 原有的 500 ms 退避使刷新跨帧。替身在记录该请求时已锁定断连结果，改脚本只影响自动补发。
    private func retryAfterDisconnect(_ page: OrderVisualHost, _ config: OrderListPageConfig,
                                      reply: OrderVisualStub.Reply, phase: OrderListPhase) async throws {
        let controller = config.controller
        let cached = controller.snapshot
        let before = OrderVisualStub.orderRequests
        try await tapBanner(page)
        OrderVisualStub.update {
            $0.offline = false
            $0.pages["self"] = reply
        }
        XCTAssertEqual(OrderVisualStub.orderRequests, before + [firstPage])
        XCTAssertEqual(controller.snapshot.query.round, cached.query.round + 1)
        XCTAssertTrue(controller.snapshot.refreshing)
        XCTAssertEqual(controller.snapshot.staleAt, cached.staleAt)
        XCTAssertEqual(controller.snapshot.phase, .stale)
        XCTAssertTrue(A11yPostTap.announcements.isEmpty)
        _ = await page.stable { _, _ in
            controller.inFlight == 0 && !controller.snapshot.refreshing && controller.snapshot.phase == phase
        }
        XCTAssertEqual(controller.snapshot.query.round, cached.query.round + 1)
        XCTAssertEqual(OrderVisualStub.orderRequests, before + [firstPage, firstPage])
        if phase != .stale {
            XCTAssertNil(controller.snapshot.staleAt)
            XCTAssertNil(try A11yTree.node(bannerRetry, in: XCTUnwrap(page.window)))
        }
    }

    private func assertSingleResult(_ expected: [String]) async throws {
        let text = try XCTUnwrap(A11yPostTap.announcements.first?.text, "结算未播报 \(A11yPostTap.posts)")
        XCTAssertTrue(expected.contains(text), "只读本轮结果，不能夹带订单号或金额 \(A11yPostTap.posts)")
        A11yAudit.finishAnnouncement(text)
        await quietWindow(0.4)
        XCTAssertEqual(A11yPostTap.announcements.count, 1, "结算和页尾重新出现不能重复播报 \(A11yPostTap.posts)")
    }
}

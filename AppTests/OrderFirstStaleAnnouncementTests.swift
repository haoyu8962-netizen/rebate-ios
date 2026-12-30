@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import UIKit
import XCTest

/// 先走在线首屏写入自购缓存。当前还是非缓存态时由真实页面操作回到默认自购，第一次出现黄条和页尾。
@MainActor
final class OrderFirstStaleAnnouncementTests: OrderPageAnnouncementTestCase {
    func testClearingFiltersIntoCachedSelfAnnouncesOnlyTheDatedBanner() async throws {
        let (page, config) = try await cachedSelf()
        let list = config.controller
        let cached = list.snapshot
        OrderVisualStub.update { $0.pages["self"] = .data(OrderVisualStub.emptyPage) }
        XCTAssertTrue(list.setPlatform("jd"))
        try await settled(page, .empty)
        XCTAssertEqual(calls.last?.query, ["scope": "self", "platform": "jd"])
        XCTAssertNil(list.snapshot.staleAt)
        XCTAssertNil(page.probes["orders.stale.text"])
        let clear = try button("orders.empty.clearFilters", on: page)
        try await firstOfflineRead(page, cached: cached, checkTimeout: true) {
            XCTAssertTrue(A11yTree.activate(clear))
        }
    }

    func testSwitchingFromShareIntoCachedSelfAnnouncesOnlyTheDatedBanner() async throws {
        let (page, config) = try await cachedSelf()
        let list = config.controller
        let cached = list.snapshot
        XCTAssertTrue(list.setScope("share"))
        try await settled(page, .empty)
        XCTAssertEqual(calls.last?.query, ["scope": "share"])
        XCTAssertEqual(list.snapshot.query.scope, "share")
        XCTAssertNil(list.snapshot.staleAt)
        XCTAssertNil(page.probes["orders.stale.text"])
        let tabs = try segment(in: XCTUnwrap(page.window))
        XCTAssertEqual(tabs.selectedSegmentIndex, 1)
        try await firstOfflineRead(page, cached: cached, checkTimeout: false) {
            tabs.selectedSegmentIndex = 0
            tabs.sendActions(for: .valueChanged)
        }
        XCTAssertEqual(tabs.selectedSegmentIndex, 0)
    }

    /// 同一行用于真正的翻页失败时，仍要立即读错误，播完才请求移焦，重试成功后只读到底。
    func testRealCursorFailureStillInterruptsThenFocusesTheRetryAndCanRecover() async throws {
        let first = try orders(1...1, next: cursor)
        let (page, config) = try await start(.init(pages: [
            "self": .data(first), "cursor:" + cursor: .error(50001),
        ]), canvas: .init(height: 1200))
        let list = config.controller
        let before = list.snapshot
        XCTAssertNotNil(before.pageError)
        XCTAssertNil(before.staleAt)
        XCTAssertNil(page.probes["orders.stale.text"])
        let request = ["scope": "self", "cursor": cursor]
        XCTAssertEqual(calls.map(\.query), [["scope": "self"], request])
        let window = try XCTUnwrap(page.window)
        let error = try XCTUnwrap(A11yTree.node("orders.pageError", in: window)).label
        XCTAssertFalse(error.isEmpty)
        try visible("orders.pageError", equals: error, page: page)
        XCTAssertEqual(A11yPostTap.announcements.map(\.text), [error])
        XCTAssertEqual(A11yPostTap.announcements.first?.queued, false)
        XCTAssertFalse(focus.focused.contains("orders.pageRetry"))
        A11yAudit.finishAnnouncement(error)
        await waitUntil("真实分页错误播完应请求移焦") { self.focus.focused.contains("orders.pageRetry") }
        let retry = try button("orders.pageRetry", on: page)
        let last = try orders(2...2)
        let key = "cursor:" + cursor
        OrderVisualStub.update { $0.pages[key] = .data(last) }
        A11yPostTap.clear()
        XCTAssertTrue(A11yTree.activate(retry))
        try await settled(page)
        XCTAssertEqual(calls.map(\.query), [["scope": "self"], request, request])
        XCTAssertEqual(list.snapshot.query.round, before.query.round)
        XCTAssertEqual(list.snapshot.items.map(\.orderId), ["LOCAL_1", "LOCAL_2"])
        XCTAssertTrue(list.snapshot.endReached)
        XCTAssertNil(list.snapshot.pageError)
        try visible("orders.end", equals: end, page: page)
        await one(end)
    }

    private func cachedSelf() async throws -> (OrderVisualHost, OrderListPageConfig) {
        let first = try orders(1...1)
        let (page, config) = try await start(.init(pages: [
            "self": .data(first), "share": .data(OrderVisualStub.emptyPage),
        ]), canvas: .init(height: 1200))
        XCTAssertEqual(calls.map(\.query), [["scope": "self"]])
        XCTAssertEqual(config.controller.snapshot.items.map(\.orderId), ["LOCAL_1"])
        XCTAssertNil(config.controller.snapshot.staleAt)
        let original = try OrderVisualData.nowMillis()
        XCTAssertEqual(config.now(), original)
        page.orders.clock = { original + 3_600_000 }
        silent("首次在线进入")
        return (page, config)
    }

    private func firstOfflineRead(_ page: OrderVisualHost, cached: OrderListSnapshot, checkTimeout: Bool,
                                  trigger: () -> Void) async throws {
        let config = try XCTUnwrap(page.orders.listConfig)
        let list = config.controller
        let before = calls.count
        let round = list.snapshot.query.round
        let sequence = list.readSequence
        let window = try XCTUnwrap(page.window)
        OrderVisualStub.update { $0.offline = true }
        focus.clearFocus()
        A11yPostTap.clear()
        trigger()
        await waitUntil("未发起自购 GET") { self.calls.count > before }
        try await settled(page, .stale)
        XCTAssertEqual(calls.dropFirst(before).map(\.query), [["scope": "self"], ["scope": "self"]])
        let current = list.snapshot
        XCTAssertEqual(current.query.round, round + 1)
        XCTAssertEqual(list.readSequence, sequence + 1)
        XCTAssertEqual(current.successfulRead, list.readSequence)
        XCTAssertEqual(current.query.scope, "self")
        XCTAssertTrue(current.query.isDefaultView)
        XCTAssertEqual(current.items, cached.items)
        XCTAssertNil(current.nextCursor)
        XCTAssertNil(current.pageError)
        let time = try XCTUnwrap(current.staleAt)
        XCTAssertEqual(time, try OrderVisualData.nowMillis())
        let displayedTime = CouliFormat.timeListPast(epochMillis: time, nowEpochMillis: config.now())
        let banner = config.texts.format(OrderErrorAction.staleKey, ["time": displayedTime])
        let network = config.texts.text(OrderErrorAction.networkKey)
        XCTAssertFalse(displayedTime.isEmpty)
        XCTAssertTrue(banner.contains(displayedTime))
        XCTAssertFalse(network.isEmpty)
        XCTAssertNotEqual(banner, network)
        XCTAssertEqual(page.probes["orders.stale.text"]?.text, banner)
        XCTAssertTrue(A11yTree.elements(window).contains { $0.label == banner && $0.frame.intersects(window.bounds) })
        try visible("orders.pageError", equals: network, page: page)
        for id in ["orders.stale.retry", "orders.pageRetry"] {
            let retry = try button(id, on: page)
            XCTAssertTrue(retry.frame.intersects(window.bounds), id)
        }
        XCTAssertFalse(focus.focused.contains("orders.pageRetry"))
        await one(banner)
        // 系统若回传别处同一句网络错误的完成事件，黄条页尾没有应当消费的等待。
        A11yAudit.finishAnnouncement(network)
        await quietWindow(checkTimeout ? 8.5 : 0.4)
        XCTAssertFalse(focus.focused.contains("orders.pageRetry"), "缓存页不应抢焦 \(focus.focused)")
        silent("网络错误结束通知和兜底计时都不应补播")
        XCTAssertEqual(calls.count, before + 2)
        XCTAssertEqual(list.snapshot, current)
    }

    private func segment(in window: UIWindow) throws -> UISegmentedControl {
        func controls(in view: UIView) -> [UISegmentedControl] {
            ((view as? UISegmentedControl).map { [$0] } ?? []) + view.subviews.flatMap { controls(in: $0) }
        }
        let visible = controls(in: window).filter {
            $0.numberOfSegments == 2 && $0.window === window && !$0.isHidden && $0.isEnabled &&
                window.bounds.intersects($0.convert($0.bounds, to: window))
        }
        return try XCTUnwrap(visible.count == 1 ? visible.first : nil, "自购和分享应为一个系统分段")
    }
}

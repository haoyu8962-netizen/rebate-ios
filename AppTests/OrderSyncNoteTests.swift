@testable import Couli
import Foundation
import OrderCore
import Orders
import SwiftUI
import UIKit
import XCTest

/// app-order-list §2 L-ORD-3 与 BR-TEXT-14 表 C。走正式 OrderListRouteView 与本机 OrderVisualStub。
/// 只看订单列表，卡片关闭只进测试会话里的本机服务，不进详情、不复制单号、不申请通知。
@MainActor
final class OrderSyncNoteTests: OrderVisualTestCase {
    let note = "下单后订单通常会在一段时间内同步到这里"

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    func testSelfPinnedHelpAndRepeatedRefreshKeepOneNoteBeforeFirstOrder() async throws {
        var data = try script()
        let pinned = try OrderVisualData.change(orderPage("A"), ["claim_entry_pinned": true])
        data.pages["self"] = .data(pinned)
        let (page, config) = try await open(data)
        try await check(page, "self-pinned", shows: true)
        XCTAssertTrue(config.controller.snapshot.claimPinned)
        XCTAssertNotNil(page.probes["orders.findPinned"])
        let round = config.controller.snapshot.query.round
        for index in 1...2 {
            await config.controller.refreshAndWait()
            try await check(page, "self-refreshed-\(index)", shows: true)
            XCTAssertEqual(config.controller.snapshot.query.round, round + index)
        }
        XCTAssertEqual(requests.map(\.query), Array(repeating: ["scope": "self"], count: 3))
    }

    func testSearchUsesCommittedQueryNotUnsavedTextInEitherDirection() async throws {
        let (page, config) = try await open(script())
        let controller = config.controller
        try await check(page, "before-search", shows: true)
        controller.updateSearchText("纯牛奶")
        try await check(page, "draft-only", shows: true)
        XCTAssertNotNil(page.probes["orders.searchBox"])
        XCTAssertEqual(controller.snapshot.searchText, "纯牛奶")
        XCTAssertNil(controller.snapshot.query.keyword)
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(controller.submitSearch())
        try await check(page, "committed-search", shows: false)
        controller.updateSearchText("")
        try await check(page, "draft-empty-still-searching", shows: false)
        XCTAssertEqual(controller.snapshot.searchText, "")
        XCTAssertEqual(controller.snapshot.query.keyword, "纯牛奶")
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(controller.clearSearch())
        try await check(page, "cleared-search", shows: true)
        XCTAssertEqual(requests.map(\.query), [
            ["scope": "self"], ["scope": "self", "q": "纯牛奶"], ["scope": "self"],
        ])
    }

    func testShareEachFilterAloneSuppressesNoteUntilReset() async throws {
        let (page, config) = try await open(script(), scope: "share")
        let controller = config.controller
        try await check(page, "share-default", shows: true, first: "F")
        XCTAssertTrue(controller.setGroup("credited"))
        try await check(page, "share-status", shows: false, first: "F")
        XCTAssertTrue(controller.setGroup(OrderQuery.all))
        try await check(page, "share-status-reset", shows: true, first: "F")
        XCTAssertTrue(controller.setPlatform("jd"))
        try await check(page, "share-platform", shows: false, first: "F")
        XCTAssertTrue(controller.setPlatform(nil))
        try await check(page, "share-platform-reset", shows: true, first: "F")
        XCTAssertTrue(controller.setMonth("2026-09"))
        try await check(page, "share-month", shows: false, first: "F")
        XCTAssertTrue(controller.setMonth(nil))
        try await check(page, "share-month-reset", shows: true, first: "F")
        let all = ["scope": "share"]
        XCTAssertEqual(requests.map(\.query), [
            all, ["scope": "share", "status_group": "credited"], all,
            ["scope": "share", "platform": "jd"], all, ["scope": "share", "paid_month": "2026-09"], all,
        ])
    }

    func testPendingArrivalAndDismissalUpdateNoteWithoutReloadingOrders() async throws {
        let (page, config) = try await open(script(), canvas: .init(height: 1280))
        let pending = try XCTUnwrap(config.pendingTrack)
        try await check(page, "before-track", shows: true)
        let orderCalls = requests
        let round = config.controller.snapshot.query.round
        OrderVisualStub.update { $0.pendingTracks = [self.track(claim: false)] }
        pending.refresh()
        try await check(page, "active-track-no-help", shows: false, pending: 1)
        XCTAssertEqual(pending.state.cards.first?.claimEntry, false)
        let window = try XCTUnwrap(page.window)
        let close = try XCTUnwrap(A11yTree.node("pendingTrack.close", in: window))
        XCTAssertTrue(close.isButton)
        XCTAssertTrue(A11yTree.activate(close))
        try await check(page, "dismissed-track", shows: true)
        XCTAssertTrue(pending.state.cards.isEmpty)
        XCTAssertEqual(OrderVisualStub.requests.filter {
            $0.method == "POST" && $0.path == "/v1/orders/pending-tracks/lnk-tb-01/dismiss"
        }.count, 1)
        XCTAssertEqual(requests, orderCalls)
        XCTAssertEqual(config.controller.snapshot.query.round, round)
    }

    func testSelfTrackDoesNotSuppressShareNoteAndReturnsOnSwitchBack() async throws {
        var data = try script()
        data.pendingTracks = [track(claim: true)]
        let (page, config) = try await open(data, canvas: .init(height: 1280))
        try await check(page, "self-track-help", shows: false, pending: 1)
        XCTAssertEqual(config.pendingTrack?.state.cards.first?.claimEntry, true)
        XCTAssertTrue(config.controller.setScope("share"))
        try await check(page, "share-hidden-track", shows: true, first: "F")
        XCTAssertEqual(config.pendingTrack?.state.cards.count, 1, "自购卡仍在服务里，分享页不展示")
        XCTAssertTrue(config.controller.setScope("self"))
        try await check(page, "self-track-restored", shows: false, pending: 1)
        XCTAssertEqual(requests.map(\.query), [["scope": "self"], ["scope": "share"], ["scope": "self"]])
    }

    func testLastVisibleTrackControlsNoteEvenWhenServiceStillReturnsDismissedTracks() async throws {
        var data = try script()
        let taobao = track(claim: false)
        let second = OrderVisualData.change(taobao, [
            "platform": "jd", "link_id": "lnk-jd-02", "attempt_id": "att-jd-02",
        ])
        data.pendingTracks = [taobao, second]
        let (page, config) = try await open(data, canvas: .init(height: 1500))
        let pending = try XCTUnwrap(config.pendingTrack)
        try await check(page, "two-track-cards", shows: false, pending: 2)
        let closed = OrderVisualData.change(taobao, ["dismissed": true])
        OrderVisualStub.update { $0.pendingTracks = [closed, second] }
        pending.refresh()
        try await check(page, "one-track-left", shows: false, pending: 1)
        XCTAssertEqual(pending.state.cards.map(\.platform), ["jd"])
        OrderVisualStub.update { $0.pendingTracks = [closed] }
        pending.refresh()
        try await check(page, "only-dismissed-tracks", shows: true)
        XCTAssertTrue(pending.state.cards.isEmpty)
        XCTAssertEqual(requests.map(\.query), [["scope": "self"]])
    }

    func testLoadingFailureAndEmptyScopesNeverShowNote() async throws {
        let data = OrderVisualStub.Script(pages: ["self": .hold, "share": .error(50001)])
        let (page, config) = try await open(data)
        let controller = config.controller
        defer { controller.leave() }
        let window = try XCTUnwrap(page.window)
        await waitUntil("首屏请求挂起并显示骨架") {
            controller.snapshot.phase == .loading && page.probes["orders.skeleton.0.card"] != nil
        }
        XCTAssertTrue(controller.snapshot.items.isEmpty)
        assertPresence(A11yTree.elements(window), A11yTree.stops(window).compactMap(\.accessibilityLabel),
                       shows: false, name: "loading")
        XCTAssertTrue(controller.setScope("share"))
        try await check(page, "share-failed", shows: false, first: nil, phase: .error)
        XCTAssertNotNil(controller.snapshot.error)
        OrderVisualStub.update { $0.pages = [:] }
        XCTAssertTrue(controller.retry())
        try await check(page, "share-empty", shows: false, first: nil, phase: .empty)
        XCTAssertTrue(controller.setScope("self"))
        try await check(page, "self-empty", shows: false, first: nil, phase: .empty)
        XCTAssertTrue(controller.setPlatform("jd"))
        try await check(page, "filter-empty", shows: false, first: nil, phase: .empty)
        page.submit("不存在的商品")
        try await check(page, "search-filter-empty", shows: false, first: nil, phase: .empty)
    }

    func testOfflineCacheWithOrderKeepsNoteUntilRecoveryEmptiesList() async throws {
        try await cacheTransition(initiallyEmpty: false)
    }

    func testOfflineEmptyCacheHasNoNoteUntilRecoveryAddsOrder() async throws {
        try await cacheTransition(initiallyEmpty: true)
    }

    private func cacheTransition(initiallyEmpty: Bool) async throws {
        let order = try orderPage("A")
        let empty = OrderVisualStub.emptyPage
        let first = initiallyEmpty ? nil : "A"
        let page = try fresh(.init(pages: ["self": .data(initiallyEmpty ? empty : order)]))
        let then = try OrderVisualData.staleAtMillis()
        let now = try OrderVisualData.nowMillis()
        page.orders.clock = { then }
        await page.showList()
        try await check(page, "seed", shows: !initiallyEmpty, first: first, phase: initiallyEmpty ? .empty : .content)
        let old = try XCTUnwrap(page.orders.listConfig?.controller)
        OrderVisualStub.update { $0.offline = true }
        page.orders.clock = { now }
        page.orders.clearDisplays()
        await page.showList()
        try await check(page, "offline-cache", shows: !initiallyEmpty, first: first, phase: .stale)
        let current = try XCTUnwrap(page.orders.listConfig?.controller)
        XCTAssertFalse(current === old)
        XCTAssertEqual(current.snapshot.staleAt, then)
        XCTAssertNotNil(page.probes["orders.stale.text"])
        OrderVisualStub.update {
            $0.offline = false
            $0.pages["self"] = .data(initiallyEmpty ? order : empty)
        }
        XCTAssertTrue(current.retryPage())
        try await check(page, "recovered", shows: initiallyEmpty, first: initiallyEmpty ? "A" : nil,
                        phase: initiallyEmpty ? .content : .empty)
        XCTAssertNil(current.snapshot.staleAt)
    }

    private func track(claim: Bool) -> [String: Any] {
        [
            "link_id": "lnk-tb-01", "attempt_id": "att-tb-01", "platform": "taobao",
            "jumped_at": "2026-10-12T09:00:00+08:00", "show_claim_entry": claim, "dismissed": false,
        ]
    }
}

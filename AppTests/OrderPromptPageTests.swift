@testable import Couli
import DesignSystem
import OrderCore
import SwiftUI
import UIKit
import XCTest

/// UI-r4。筛选、同步卡和帮助入口只用本机订单应答。测试不发起系统权限请求。
@MainActor
final class OrderPromptPageTests: OrderVisualTestCase {
    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    private func controls(_ page: OrderVisualHost) throws -> [A11yNode] {
        A11yTree.elements(try XCTUnwrap(page.window)).filter(\.isButton)
    }

    func testClearKeywordKeepsAllAppliedFiltersAndReturnsToSelfResults() async throws {
        let (page, _) = try await openList(listScript())
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        controller.setPlatform("jd")
        controller.setMonth("2026-10")
        controller.setGroup("estimating")
        controller.updateSearchText("收纳箱")
        controller.submitSearch()
        _ = await page.stable { _, _ in controller.snapshot.phase == .empty }
        let actions = try controls(page)
        XCTAssertNotNil(actions.first { $0.label == "清除筛选" })
        let clear = try XCTUnwrap(actions.first { $0.label == "清除搜索" })
        let before = OrderVisualStub.orderRequests.count
        XCTAssertTrue(A11yTree.activate(clear))
        _ = await page.stable { _, _ in controller.snapshot.phase == .content }
        let firstPages = OrderVisualStub.orderRequests.dropFirst(before).filter { $0.query["cursor"] == nil }
        XCTAssertEqual(firstPages.map(\.query), [
            ["scope": "self", "status_group": "estimating", "platform": "jd", "paid_month": "2026-10"],
        ])
        XCTAssertTrue(controller.snapshot.searchText.isEmpty)
        XCTAssertNil(controller.snapshot.query.keyword)
    }

    func testPendingRowsShowOnlyOneHelpEntryAndRestorePinnedHelpWhenNoLongerEligible() async throws {
        var script = try listScript(self: "list_self_pinned")
        script.pendingTracks = ["jd", "taobao"].map { name in
            ["attempt_id": "attempt-" + name, "link_id": "link-" + name, "platform": name,
             "show_claim_entry": true, "dismissed": false]
        }
        let page = try fresh(script)
        await page.showList(.init(height: 1500))
        let config = try XCTUnwrap(page.orders.listConfig)
        let pending = try XCTUnwrap(config.pendingTrack)
        _ = await page.stable { _, _ in
            pending.state.cards.count == 2 && config.controller.snapshot.claimPinned
        }
        let buttons = try controls(page)
        XCTAssertEqual(buttons.filter { $0.id == "pendingTrack.claim" }.count, 1, "多个平台同步只展示一处帮助")
        XCTAssertEqual(buttons.filter { $0.id == "pendingTrack.close" }.count, 2, "每个平台仍能独立关闭")
        XCTAssertLessThanOrEqual(buttons.filter { $0.id == "pendingTrack.notify" }.count, 1)
        XCTAssertNil(page.probes["orders.findPinned"])
        XCTAssertNil(page.probes["orders.findEntry"])
        OrderVisualStub.update { $0.pendingTracks = [] }
        pending.refresh()
        _ = await page.stable { host, _ in pending.state.cards.isEmpty && host.probes["orders.findPinned"] != nil }
        XCTAssertNil(page.probes["orders.findEntry"])
        XCTAssertNotNil(page.probes["orders.findPinned"])
        XCTAssertFalse(try controls(page).contains { $0.id == "pendingTrack.claim" })
    }

    func testOfflinePageOffersRetryNextToTheCacheTime() async throws {
        let page = try fresh(listScript())
        try await page.prepareStale(.init())
        _ = await page.stable { host, _ in host.probes["orders.stale"] != nil }
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        let retry = try XCTUnwrap(controls(page).first { $0.id == "orders.staleRetry" })
        XCTAssertGreaterThanOrEqual(retry.frame.height, CouliHitTarget.minimum - 0.5)
        XCTAssertGreaterThanOrEqual(retry.frame.width, CouliHitTarget.minimum - 0.5)
        XCTAssertLessThanOrEqual(retry.frame.maxY, try rect("orders.tabs").minY + 1)
        OrderVisualStub.update { $0.offline = false }
        let before = OrderVisualStub.orderRequests.count
        XCTAssertTrue(A11yTree.activate(retry))
        _ = await page.stable { _, _ in controller.snapshot.phase == .content }
        let firstPages = OrderVisualStub.orderRequests.dropFirst(before).filter { $0.query["cursor"] == nil }
        XCTAssertEqual(firstPages.count, 1)
        XCTAssertNil(page.probes["orders.stale"])
    }
}

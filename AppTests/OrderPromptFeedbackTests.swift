@testable import Couli
import DesignSystem
import OrderCore
import UIKit
import XCTest

/// 使用订单页的真实按钮、无障碍树和本机应答，避免只校验字符串或按钮数量。
@MainActor
final class OrderPromptFeedbackTests: OrderVisualTestCase {
    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    private func buttons(_ id: String, in window: UIWindow) -> [A11yNode] {
        A11yTree.elements(window).filter { $0.id == id && $0.isButton }
    }

    func testCloseAnnouncementsIdentifyPlatformAndActivateOnlyThatPlatformsDismissal() async throws {
        var script = try listScript(self: "history")
        script.pendingTracks = ["jd", "taobao"].map { platform in
            ["link_id": "link-" + platform, "attempt_id": "attempt-" + platform, "platform": platform,
             "jumped_at": "2026-10-12T10:20:00+08:00", "show_claim_entry": true, "dismissed": false]
        }
        let page = try fresh(script)
        await page.showList(.init(height: 1500))
        let config = try XCTUnwrap(page.orders.listConfig)
        let service = try XCTUnwrap(config.pendingTrack)
        _ = await page.stable { _, _ in service.state.cards.count == 2 }
        let window = try XCTUnwrap(page.window)
        let close = buttons("pendingTrack.close", in: window)
        XCTAssertEqual(close.count, 2)
        let jd = config.texts.text("platform.jd")
        let taobao = config.texts.text("platform.taobao")
        XCTAssertFalse(jd.isEmpty)
        XCTAssertFalse(taobao.isEmpty)
        let spoken = close.map { $0.label + $0.value }
        XCTAssertEqual(Set(spoken).count, 2, "两个关闭按钮独立聚焦时必须能听出对应平台")
        XCTAssertEqual(spoken.filter { $0.contains(jd) && !$0.contains(taobao) }.count, 1)
        XCTAssertEqual(spoken.filter { $0.contains(taobao) && !$0.contains(jd) }.count, 1)
        let chosen = try XCTUnwrap(close.first { ($0.label + $0.value).contains(taobao) })
        XCTAssertTrue(A11yTree.activate(chosen))
        _ = await page.stable { _, _ in service.state.busy.isEmpty && service.state.cards.count == 1 }
        XCTAssertEqual(service.state.cards.map(\.platform), ["jd"])
        let dismissals = OrderVisualStub.requests.filter { $0.method == "POST" && $0.path.hasSuffix("/dismiss") }
        XCTAssertEqual(dismissals.map(\.path), ["/v1/orders/pending-tracks/link-taobao/dismiss"])
        XCTAssertEqual(buttons("pendingTrack.close", in: window).count, 1)
    }

    func testRetryWhileStillOfflineGivesFreshFeedbackAndKeepsTheOriginalCacheTime() async throws {
        A11yAudit.installTap(self, voiceOver: true)
        let page = try fresh(listScript(self: "history"))
        try await page.prepareStale()
        _ = await page.stable { host, _ in host.probes["orders.stale"] != nil }
        let window = try XCTUnwrap(page.window)
        let config = try XCTUnwrap(page.orders.listConfig)
        let controller = config.controller
        let before = controller.snapshot
        XCTAssertEqual(before.phase, .stale)
        XCTAssertFalse(before.items.isEmpty)
        XCTAssertEqual(before.staleAt, try OrderVisualData.staleAtMillis())
        let message = config.texts.text(OrderErrorAction.networkKey)
        XCTAssertFalse(message.isEmpty)
        let button = try XCTUnwrap(buttons("orders.staleRetry", in: window).first)
        let reads = OrderVisualStub.orderRequests.count
        A11yPostTap.clear()
        XCTAssertTrue(A11yTree.activate(button))
        await waitUntil("按钮必须触发新一轮实际读取，并等断网应答结算") {
            OrderVisualStub.orderRequests.count > reads && controller.inFlight == 0 && !controller.snapshot.refreshing
        }
        XCTAssertEqual(controller.snapshot.query.round, before.query.round + 1)
        XCTAssertEqual(controller.snapshot.phase, .stale)
        XCTAssertEqual(controller.snapshot.items, before.items)
        XCTAssertEqual(controller.snapshot.staleAt, before.staleAt)
        XCTAssertFalse(controller.loadMore())
        let feedback = await A11yAudit.waitAnnouncement(containing: message)
        XCTAssertNotNil(feedback, "不能只留下点击前就存在的缓存提示，重试失败需要新的网络错误反馈")
        if feedback != nil {
            await waitUntil("同一反馈也应显示在屏幕上", timeout: 1) {
                A11yTree.elements(window).contains { $0.label.contains(message) }
            }
        }
        XCTAssertEqual(buttons("orders.staleRetry", in: window).count, 1)
        XCTAssertNotNil(page.probes["orders.stale"])
        OrderVisualStub.update { $0.offline = false }
        let again = try XCTUnwrap(buttons("orders.staleRetry", in: window).first)
        XCTAssertTrue(A11yTree.activate(again))
        _ = await page.stable { _, _ in controller.snapshot.phase == .content }
        XCTAssertNil(controller.snapshot.staleAt)
        XCTAssertNil(page.probes["orders.stale"])
    }
}

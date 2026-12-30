@testable import Couli
import DesignSystem
import OrderCore
import UIKit
import XCTest

/// 已有详情的下拉刷新失败后，用户仍能看到原单并在页面内重试。接口全部为本机应答。
@MainActor
final class OrderDetailRefreshPageTests: OrderVisualTestCase {
    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    private func opened() async throws -> (OrderVisualHost, OrderDetailController) {
        let detail = try OrderVisualData.detail("detail_estimated")
        let id = try XCTUnwrap(detail["order_id"] as? String)
        let page = try fresh(.init(details: [id: .data(detail)]))
        try await page.showDetail(id, .init(height: 1370))
        _ = await page.stable { host, _ in host.probes["orderDetail.product"] != nil }
        let controller = try XCTUnwrap(page.orders.details.values.first?.controller)
        XCTAssertEqual(controller.snapshot.phase, .content)
        XCTAssertNil(page.probes["orderDetail.stale"])
        return (page, controller)
    }

    private func retry(_ page: OrderVisualHost) throws -> A11yNode {
        let window = try XCTUnwrap(page.window)
        let buttons = A11yTree.elements(window).filter { $0.id == "orderDetail.staleRetry" }
        XCTAssertEqual(buttons.count, 1, "刷新失败保留一处可重试入口")
        let button = try XCTUnwrap(buttons.first)
        XCTAssertGreaterThanOrEqual(button.frame.height, CouliHitTarget.minimum - 0.5)
        XCTAssertGreaterThanOrEqual(button.frame.width, CouliHitTarget.minimum - 0.5)
        return button
    }

    func testOfflineRefreshPreservesOriginalReadTimeAndRetryClearsBanner() async throws {
        let (page, controller) = try await opened()
        let original = controller.snapshot.detail
        let later = try OrderVisualData.nowMillis() + 60 * 60 * 1000
        page.orders.clock = { later }
        OrderVisualStub.update { $0.offline = true }
        await controller.refreshAndWait()
        _ = await page.stable()
        XCTAssertEqual(original, controller.snapshot.detail)
        XCTAssertNotNil(page.probes["orderDetail.product"])
        let button = try retry(page)
        let elements = try A11yTree.elements(XCTUnwrap(page.window))
        XCTAssertTrue(elements.contains { $0.label.contains("10:30") },
                      "数据时间取上次成功应答，不能拿失败时刻 11:30 代替")
        let reads = OrderVisualStub.orderRequests.count
        OrderVisualStub.update { $0.offline = false }
        XCTAssertTrue(A11yTree.activate(button))
        _ = await page.stable { host, _ in host.probes["orderDetail.stale"] == nil && !controller.snapshot.refreshing }
        XCTAssertEqual(OrderVisualStub.orderRequests.count, reads + 1)
        XCTAssertEqual(controller.snapshot.phase, .content)
        XCTAssertEqual(original, controller.snapshot.detail)
    }

    func testServerFailureKeepsTraceAndUnavailableOrderRemovesTheOldContent() async throws {
        let (page, controller) = try await opened()
        let id = controller.orderId
        OrderVisualStub.update { $0.details[id] = .error(50001) }
        await controller.refreshAndWait()
        _ = await page.stable()
        let button = try retry(page)
        let elements = try A11yTree.elements(XCTUnwrap(page.window))
        XCTAssertTrue(elements.contains { $0.label.contains("000123") }, "服务端错误提供实际追踪尾号")
        XCTAssertFalse(elements.contains { $0.label.contains("网络不可用") }, "服务端异常不可误报为离线")
        OrderVisualStub.update { $0.details[id] = .error(30701) }
        XCTAssertTrue(A11yTree.activate(button))
        _ = await page.stable { _, _ in controller.snapshot.phase == .empty }
        XCTAssertNil(controller.snapshot.detail)
        XCTAssertNil(page.probes["orderDetail.stale"])
        XCTAssertNil(page.probes["orderDetail.product"])
        XCTAssertFalse(controller.retry())
    }
}

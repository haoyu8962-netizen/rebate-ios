@testable import Couli
import OrderCore
import Router
import SwiftUI
import UIKit
import XCTest

/// 复用订单视觉宿主、本机应答与生产路由的生命周期。不打开真实网页。
@MainActor
final class OrderDetailNavigationPageTests: OrderVisualTestCase {
    func testErrorSurvivesCoveredDetailAndOnlyPopLeavesThePage() async throws {
        let page = try fresh(.init(details: ["M": .error(50001)]))
        try await page.showDetail("M")
        let router = page.fixture.routing.router
        let destination = try XCTUnwrap(router.path.last)
        _ = await page.stable { host, _ in host.orders.details[destination.id]?.controller?.snapshot.phase == .error }
        let controller = try XCTUnwrap(page.orders.details[destination.id]?.controller)
        let window = try XCTUnwrap(page.window)
        let bars = BindPhoneLayoutCanvas.all(window).compactMap { $0 as? UINavigationBar }
            .filter { !$0.isHidden && $0.alpha > 0 && $0.window === window }
        XCTAssertEqual(bars.count, 1, "错误态仍要有系统返回导航")
        let existing = router.primaryNavigation
        let reads = OrderVisualStub.orderRequests.count
        router.open(RouteRequest(route: "Help", from: .inApp))
        let help = try XCTUnwrap(router.path.last)
        XCTAssertEqual(help.route, "Help")
        _ = await page.stable()
        XCTAssertFalse(controller.isLeft, "被覆盖不应作废页面")
        existing.wrappedValue = []
        XCTAssertEqual(router.path.last?.id, help.id, "延迟的返回事件不移除新的目的地")
        router.close(help)
        _ = await page.stable()
        XCTAssertTrue(page.orders.details[destination.id]?.controller === controller)
        XCTAssertEqual(controller.snapshot.phase, .error)
        XCTAssertEqual(OrderVisualStub.orderRequests.count, reads, "返回详情沿用已有错误，不自动重发")
        router.primaryNavigation.wrappedValue = []
        XCTAssertTrue(controller.isLeft, "出栈时立即作废旧详情")
        XCTAssertNil(page.orders.details[destination.id])
        XCTAssertFalse(controller.retry())
        XCTAssertEqual(OrderVisualStub.orderRequests.count, reads)
    }
}

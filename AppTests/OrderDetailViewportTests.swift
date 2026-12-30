import DesignSystem
import SwiftUI
import UIKit
import XCTest

/// 外层内容和卡片若一起被撑宽，原来的相对边距断言仍成立。这里直接以宿主窗口为界。
@MainActor
final class OrderDetailViewportTests: OrderVisualTestCase {
    func testMaskAndCardStayWithin320PointAccessibilityViewport() async throws {
        try A11yTree.enable(self)
        for sample in ["detail_estimated", "detail_stress", "detail_clawed_two"] {
            let (page, image) = try await openDetail(
                sample, canvas: .init(width: 320, height: 1800, size: .accessibility3)
            )
            let window = try XCTUnwrap(page.window)
            let viewport = window.bounds
            XCTAssertEqual(viewport.width, 320, accuracy: 0.01, sample)
            let card = try rect("orderDetail.statusCard")
            assertNear(card.minX, viewport.minX + 16, 1, "\(sample) 状态卡左边距")
            assertNear(card.maxX, viewport.maxX - 16, 1, "\(sample) 状态卡右边距")
            let caption = try record("orderDetail.status.caption")
            XCTAssertGreaterThan(caption.fontSize, caption.baseFontSize, "\(sample) 确认使用辅助字号")
            let eyes = A11yTree.elements(window).filter { $0.id == "order.mask" && $0.isButton }
            XCTAssertEqual(eyes.count, 1, "\(sample) 金额显隐应为一个独立按钮")
            let eye = try XCTUnwrap(eyes.first, sample)
            let hit = window.convert(eye.frame, from: nil as UIWindow?)
            XCTAssertGreaterThanOrEqual(hit.width, 44, sample)
            XCTAssertGreaterThanOrEqual(hit.height, 44, sample)
            assertInside(hit, viewport, "\(sample) 整个显隐按钮都要在屏幕内")
            assertInside(hit, card, "\(sample) 显隐按钮须在状态卡内")
            assertDisjoint(hit, caption.rect, "\(sample) 显隐按钮不能遮住订单状态")
            let ink = ProductVisualPixels.RGB(CouliColor.textSecondary, dark: false)
            let count = ProductVisualPixels(image).count(in: hit.insetBy(dx: 4, dy: 4)) {
                $0.near(ink, tolerance: 25)
            }
            XCTAssertGreaterThan(count, 0, "\(sample) 命中区里必须能看到图标")
        }
    }
}

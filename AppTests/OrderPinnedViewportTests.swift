@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import SwiftUI
import UIKit
import XCTest

/// L-ORD-3 的 390 × 844 视口校准。保留原始 A、C 两图的像素阈值和双帧稳定判据。
/// 同一窗口先证明置顶时只有 C 卡头入屏，再把 C 完整滚入，最后回到原位置检查业务行为。
@MainActor
final class OrderPinnedViewportTests: OrderVisualTestCase {
    func testPinnedEntryAndThumbnailVisibilityInOriginalWindow() async throws {
        let (plain, shot) = try await openList(listScript())
        XCTAssertNotNil(plain.probes["orders.findEntry"])
        XCTAssertNil(plain.probes["orders.findPinned"])
        try checkPixels(plain, image: shot, stage: "未置顶首屏", visibleC: true)

        let page = try await openPinnedViewport()
        XCTAssertNil(page.probes["orders.findEntry"])
        let pinned = try rect("orders.findPinned")
        let title = try rect("orders.titleRow")
        let tabs = try rect("orders.tabs")
        let content = try rect("orders.content")
        XCTAssertGreaterThanOrEqual(pinned.minY, title.maxY - 0.5)
        XCTAssertGreaterThanOrEqual(pinned.minY, tabs.maxY - 0.5, "置顶行不挤下分段")
        try assertPinnedBetweenFiltersAndFirstOrder(pinned)
        assertNear(pinned.minX, content.minX + 16, 1, "置顶行左缘")
        assertNear(pinned.maxX, content.maxX - 16, 1, "置顶行右缘")
        XCTAssertGreaterThanOrEqual(pinned.height, 43.5)
        try assertFont("orders.findPinned.label", base: 17, "置顶行文字")
        let icon = try rect("orders.findPinned.icon")
        assertNear(icon.width, 20, 1, "置顶行图标")
        assertInside(icon, pinned, "图标在置顶行内")
    }

    func testUnknownIdentityAfterReturningToOriginalPinnedViewport() async throws {
        let page = try await openPinnedViewport()
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        XCTAssertNotNil(page.probes["orders.findPinned"])
        XCTAssertNil(page.probes["orders.findEntry"])
        page.fixture.store.failReads(fromNth: 1)
        defer { page.fixture.store.disarm() }
        _ = controller.setScope("share")
        _ = await page.stable { _, _ in controller.snapshot.phase == .error }
        XCTAssertEqual(controller.snapshot.query.scope, "share")
        XCTAssertEqual(controller.snapshot.phase, .error)
        XCTAssertTrue(controller.snapshot.identityPending)
        XCTAssertNil(page.probes["orders.findPinned"])
        XCTAssertNotNil(page.probes["orders.findEntry"])
    }
}

extension OrderVisualTestCase {
    func assertPinnedBetweenFiltersAndFirstOrder(_ pinned: CGRect) throws {
        for filter in ["status", "platform", "month"] {
            let hit = try rect("orders.filter." + filter + ".hit")
            XCTAssertGreaterThanOrEqual(pinned.minY, hit.maxY - 0.5, "置顶行须在所有筛选按钮下方")
        }
        if let search = host?.probes["orders.searchBox"]?.rect {
            XCTAssertGreaterThanOrEqual(pinned.minY, search.maxY - 0.5, "置顶行在搜索框下方")
        }
        XCTAssertLessThanOrEqual(pinned.maxY, try rect("order.card.A").minY + 0.5, "置顶行在首单之前")
    }

    /// 置顶会使第三张缩略图移到 844 点视口下方，仍在原窗口逐张验证实绘并回顶。
    @discardableResult
    func openPinnedViewport() async throws -> OrderVisualHost {
        let page = try fresh(listScript(self: "list_self_pinned"))
        await page.showList()
        let first = await page.stable { host, image in
            host.probes["orders.findPinned"] != nil && host.probes["order.card.C.image"] != nil
                && OrderVisualImages.served.contains { $0.hasSuffix("/order-v/C.png") }
                && host.thumbnailDrawn(image, id: "A")
        }
        let shot = try XCTUnwrap(first)
        XCTAssertEqual(OrderVisualStub.orderRequests.map(\.line), ["GET /v1/orders?scope=self"])
        let card = try rect("order.card.C")
        let picture = try rect("order.card.C.image")
        XCTAssertLessThan(card.minY, shot.size.height, "C 卡片已有一部分进屏")
        XCTAssertGreaterThanOrEqual(picture.minY, shot.size.height, "C 图片整体在截图之外")
        try checkPixels(page, image: shot, stage: "置顶首屏", visibleC: false)

        let window = try XCTUnwrap(page.window)
        let scroll = try XCTUnwrap(OrderListVisualReviewR2Tests.listScrollView(in: window))
        let start = scroll.contentOffset
        let bottom = shot.size.height - page.canvas.bottom
        let travel = picture.maxY - bottom + 16
        scroll.setContentOffset(CGPoint(x: start.x, y: start.y + travel), animated: false)
        let moved = await page.stable { host, image in
            guard let frame = host.probes["order.card.C.image"]?.rect, frame.maxY <= bottom else { return false }
            return ["A", "C"].allSatisfy { host.thumbnailDrawn(image, id: $0) }
        }
        let visible = try XCTUnwrap(moved)
        XCTAssertTrue(window === page.window)
        XCTAssertGreaterThan(scroll.contentOffset.y, start.y)
        let current = try rect("order.card.C.image")
        assertNear(current.minY, picture.minY - (scroll.contentOffset.y - start.y), 1, "探针跟随实际滚动")
        XCTAssertLessThanOrEqual(current.maxY, bottom)
        try checkPixels(page, image: visible, stage: "置顶滚至 C 完整可见", visibleC: true)

        scroll.setContentOffset(start, animated: false)
        let restored = await page.stable { host, image in
            guard let frame = host.probes["order.card.C.image"]?.rect else { return false }
            return abs(frame.minY - picture.minY) <= 1 && host.probes["orders.findPinned"] != nil
                && host.thumbnailDrawn(image, id: "A")
        }
        try checkPixels(page, image: XCTUnwrap(restored), stage: "置顶回顶", visibleC: false)
        XCTAssertTrue(window === page.window)
        XCTAssertEqual(page.orders.listConfig?.controller.snapshot.query.scope, "self")
        return page
    }

    fileprivate func checkPixels(_ page: OrderVisualHost, image: UIImage, stage: String, visibleC: Bool) throws {
        XCTAssertEqual(image.size, CGSize(width: 390, height: 844))
        let pixels = ProductVisualPixels(image)
        var detail = "\(stage) size=\(image.size) scale=\(image.scale)"
        for id in ["A", "C"] {
            XCTAssertTrue(OrderVisualImages.served.contains { $0.hasSuffix("/order-v/\(id).png") })
            let card = try rect("order.card.\(id)")
            let picture = try rect("order.card.\(id).image")
            assertInside(picture, card, "商品图在 \(id) 卡内")
            assertNear(picture.width, 64, 0.5, "\(id) 图片宽度")
            assertNear(picture.height, 64, 0.5, "\(id) 图片高度")
            let count = pixels.count(in: picture, step: 2) { $0.isStripe }
            let drawn = page.thumbnailDrawn(image, id: id)
            detail += "\n\(id) card=\(card) image=\(picture) stripe=\(count) drawn=\(drawn)"
            if id == "C", !visibleC {
                XCTAssertGreaterThanOrEqual(picture.minY, image.size.height)
                XCTAssertEqual(count, 0)
                XCTAssertFalse(drawn)
            } else {
                XCTAssertGreaterThanOrEqual(count, 400)
                XCTAssertTrue(drawn)
            }
        }
        for item in [XCTAttachment(image: image), XCTAttachment(string: detail)] {
            item.name = stage
            item.lifetime = .keepAlways
            add(item)
        }
    }
}

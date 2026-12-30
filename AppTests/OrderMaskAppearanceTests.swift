@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import SwiftUI
import UIKit
import XCTest

/// 同一状态、同一实付金额。用稳定截图中标签和星号各自的实绘墨色判断，不能靠颜色推断返利值是否存在。
@MainActor
final class OrderMaskAppearanceTests: OrderAmountDisplayCase {
    private typealias RGB = ProductVisualPixels.RGB

    private struct Ink {
        let stars: RGB
        let label: RGB
    }

    func testPaidListMasksLookIdenticalInLightAndDark() async throws {
        try await compareList(status: "PAID", share: false)
    }

    func testSharedWaitingListMasksLookIdenticalInLightAndDark() async throws {
        try await compareList(status: "WAITING", share: true)
    }

    func testPaidDetailMasksLookIdenticalInLightAndDark() async throws {
        try await compareDetail("detail_price_compare_risk", field: "est_rebate_fen", label: "预估返")
    }

    func testSharedWaitingDetailMasksLookIdenticalInLightAndDark() async throws {
        try await compareDetail("detail_share", field: "est_rebate_fen", label: "预估推广收益")
    }

    func testCreditedDetailMasksLookIdenticalInLightAndDark() async throws {
        try await compareDetail("detail_settled", field: "actual_fen", label: "实返")
    }

    func testReversedDetailMasksLookIdenticalInLightAndDark() async throws {
        try await compareDetail("detail_clawed_back", field: "clawback_fen", label: "扣回")
    }

    private func compareList(status: String, share: Bool) async throws {
        let scope = share ? "share" : "self"
        let ids = ["81", "82", "83"]
        var rows = try ids.map { try row(status, id: $0, share: share) }
        for index in rows.indices {
            rows[index]["pay_amount_fen"] = 4560
        }
        rows[0]["est_rebate_fen"] = 123
        rows[1]["est_rebate_fen"] = 0
        if share {
            rows[2].removeValue(forKey: "est_rebate_fen")
        } else {
            rows[2]["est_rebate_fen"] = NSNull()
        }
        let data: [String: Any] = [
            "items": rows, "next_cursor": NSNull(), "earliest_visible_date": NSNull(), "claim_entry_pinned": false,
        ]
        let decoded = try XCTUnwrap(OrderJSON.listData(data))
        XCTAssertEqual(decoded.items.map(\.estRebateFen), [123, 0, nil])
        XCTAssertTrue(decoded.items.allSatisfy { $0.payAmountFen == 4560 && $0.isShare == share })
        let script = OrderVisualStub.Script(pages: [scope: .data(data)])
        for dark in [false, true] {
            let name = "\(scope)-\(status)-dark-\(dark)"
            let (page, image) = try await openList(script, scope: scope, canvas: .init(height: 1200, dark: dark),
                                                   hidden: true, waitFor: "order.card.83.amount.right", images: [])
            let scene = try captureMask(page, image: image, name: name)
            let colors = try ids.map { id -> Ink in
                let key = "order.card.\(id).amount.right"
                let node = try summary(scene, id: id, share: share)
                try assertValue(key, label: share ? "预估推广收益" : "预估返", value: "****", scene: scene, summary: node)
                XCTAssertTrue(normalized(node.label).contains("实付金额" + OrderVisualData.money(4560)))
                XCTAssertFalse(node.label.contains(OrderVisualData.money(123)))
                return try sample(key, in: scene, dark: dark)
            }
            let known = try XCTUnwrap(colors.first)
            for other in colors.dropFirst() {
                assertSameInk(known, other, name)
            }
        }
    }

    private func compareDetail(_ source: String, field: String, label: String) async throws {
        var original = try OrderVisualData.detail(source)
        original["image_url"] = NSNull()
        let payment = try XCTUnwrap(OrderJSON.detail(original)?.summary.payAmountFen)
        let amount = try XCTUnwrap(original[field] as? NSNumber)
        XCTAssertGreaterThan(amount.int64Value, 0)
        for dark in [false, true] {
            let name = "\(source)-dark-\(dark)"
            let known = try await detailInk(original, label: label, payment: payment, dark: dark, name: name + "-known")
            var missing = original
            missing[field] = NSNull()
            let absent = try await detailInk(missing, label: label, payment: payment, dark: dark, name: name + "-null")
            assertSameInk(known, absent, name)
        }
    }

    private func detailInk(_ data: [String: Any], label: String, payment: Int64, dark: Bool,
                           name: String) async throws -> Ink {
        let detail = try XCTUnwrap(OrderJSON.detail(data))
        XCTAssertEqual(detail.summary.payAmountFen, payment)
        let (page, image) = try await openDetail(data, canvas: .init(height: 1500, dark: dark), hidden: true)
        let scene = try captureMask(page, image: image, name: name)
        let key = "orderDetail.amount.rebate"
        try assertValue(key, label: label, value: "****", scene: scene)
        try assertValue("orderDetail.amount.paid", label: "实付金额", value: OrderVisualData.money(payment), scene: scene)
        return try sample(key, in: scene, dark: dark)
    }

    private func captureMask(_ page: OrderVisualHost, image: UIImage, name: String) throws -> Frame {
        let window = try XCTUnwrap(page.window)
        XCTAssertEqual(page.canvas.size, .large)
        XCTAssertTrue(page.orders.mask.hidden)
        let scene = Frame(nodes: A11yTree.elements(window),
                          stops: A11yTree.stops(window).compactMap(\.accessibilityLabel),
                          image: image, pixels: ProductVisualPixels(image))
        XCTAssertTrue(scene.nodes.contains { $0.isButton && $0.id == "order.mask" && $0.label == "显示金额" })
        noMissing(scene)
        let screenshot = XCTAttachment(image: image, quality: .original)
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        return scene
    }

    private func sample(_ key: String, in scene: Frame, dark: Bool) throws -> Ink {
        let box = try record(key)
        XCTAssertEqual(box.fontSize, box.baseFontSize, accuracy: 0.5, "用原字号核对星号，不截小图或缩放")
        let surface = RGB(CouliColor.backgroundSurface, dark: dark)
        let stars = try foreground(box.rect, scene: scene, surface: surface)
        let label = try foreground(rect(key + ".label"), scene: scene, surface: surface)
        return Ink(stars: stars, label: label)
    }

    /// 从原图取最实的笔画。至少还有相邻颜色的多个像素，不能把一个孤立像素或整片背景当作字色。
    private func foreground(_ bounds: CGRect, scene: Frame, surface: RGB) throws -> RGB {
        let pixels = scene.pixels
        assertInside(bounds, CGRect(origin: .zero, size: scene.image.size), "金额框完整在屏内")
        let paper = count(pixels, in: bounds, near: surface)
        XCTAssertGreaterThan(paper, 0, "本次主题实际卡底应为 \(surface)")
        var best: RGB?
        var contrast = 40
        let ink = pixels.count(in: bounds) { pixel in
            let delta = max(abs(pixel.red - surface.red), abs(pixel.green - surface.green),
                            abs(pixel.blue - surface.blue))
            if delta > contrast {
                contrast = delta
                best = pixel
            }
            return delta > 40
        }
        XCTAssertGreaterThan(ink, 8)
        let color = try XCTUnwrap(best, "没有实绘笔画")
        XCTAssertGreaterThan(count(pixels, in: bounds, near: color), 4)
        return color
    }

    private func assertSameInk(_ known: Ink, _ other: Ink, _ name: String) {
        XCTAssertTrue(known.stars.near(other.stars, tolerance: 4),
                      "\(name) 星号颜色暴露金额状态，已知 \(known.stars)，对照 \(other.stars)")
        XCTAssertTrue(known.label.near(other.label, tolerance: 4),
                      "\(name) 标签颜色暴露金额状态，已知 \(known.label)，对照 \(other.label)")
    }
}

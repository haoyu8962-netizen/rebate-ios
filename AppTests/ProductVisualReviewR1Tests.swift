@testable import Couli
import DesignSystem
import Foundation
import SwiftUI
import UIKit
import XCTest

/// APP-06v-a 测试 v2：独立评审 r1 S2-4 提的用例缺口（比价行 200%、头图加载失败、有价格 + 金额未知）。判据沿用 v1，不放宽。
@MainActor
final class ProductVisualReviewR1Tests: ProductVisualTestCase {
    // MARK: - S2-4-1 比价原因行在 200% 下不撑高；命中区不压胶囊、主价与标题（R4 起正常报价没有取价行）

    func testCompareReasonAtLargeTextKeepsVisualRowAndHitClearOfCapsuleAndFetchedRow() async throws {
        let cases: [ProductVisualHost.Canvas] = [
            .init(), .init(width: 320, size: .accessibility3), .init(width: 390, size: .accessibility3),
        ]
        for canvas in cases {
            let name = "比价行@\(Int(canvas.width))/\(canvas.size)"
            let page = try await openRecheckedProduct(compare: true, canvas: canvas)
            let row = try page.probes.rect("product.compareReason")
            let capsule = try page.probes.rect("product.compareReason.capsule")
            let label = try page.probes.rect("product.similar.label")
            let hit = try page.probes.rect("product.similar")
            let price = try page.probes.rect("product.amount.price")
            let title = try page.probes.rect("product.title")
            XCTAssertNil(page.probes["product.fetchedAt"], "\(name)：正常报价不显示取价行")
            let visual = capsule.union(label)
            assertNear(row.minY, visual.minY, 1, "\(name)：原因行上缘 = 胶囊与按钮字的上缘（命中区不撑高）")
            assertNear(row.maxY, visual.maxY, 1, "\(name)：原因行下缘 = 胶囊与按钮字的下缘（命中区不撑高）")
            if canvas.size == .large {
                assertNear(row.height, 32, 2, "\(name)：默认字号视觉行 32")
            }
            XCTAssertGreaterThanOrEqual(hit.width, 44 - 0.01, "\(name)：命中宽 ≥ 44")
            XCTAssertGreaterThanOrEqual(hit.height, 44 - 0.01, "\(name)：命中高 ≥ 44")
            assertNear(hit.midY, label.midY, 1, "\(name)：命中区以按钮字为中心上下对称扩展")
            assertInside(label, hit, "\(name)：按钮字在命中区内")
            assertDisjoint(hit, capsule, "\(name)：命中区不压到胶囊（折行后按钮单独一行时也不行）")
            assertDisjoint(hit, price, "\(name)：命中区不压到主价")
            assertDisjoint(hit, title, "\(name)：命中区不压到标题")
            let coupon = try entry(ProductDetailEntry.coupon, on: page)
            assertDisjoint(hit, coupon.frame, "\(name)：命中区不压到券入口")
            XCTAssertLessThanOrEqual(row.maxY, title.minY + 0.5, "\(name)：标题在原因行之下")
        }
    }

    // MARK: - S2-4-2 头图加载失败：只显示占位底

    func testFailedHeroShowsPlaceholderOnlyWithSameFrame() async throws {
        var card = try ProductVisualCards.screenshotCard("tb_coupon_range")
        card["image"] = "https://img.example.test/product-v/broken.png"
        let (page, image) = try await open(card: card, expectImage: false)
        XCTAssertTrue(ProductVisualImages.served.contains { $0.hasSuffix("/product-v/broken.png") }, "前提：请求了失败图")
        let hero = try page.probes.rect("product.hero")
        assertNear(hero.width, 358, 0.5, "失败时头图框不变（宽）")
        assertNear(hero.height, hero.width * ProductVisualLayoutTests.heroRatio, 1, "失败时头图框不变（比例）")
        let pixels = ProductVisualPixels(image)
        let placeholder = ProductVisualPixels.RGB(CouliColor.backgroundPlaceholder, dark: false)
        let inner = hero.insetBy(dx: 3, dy: 3)
        XCTAssertEqual(pixels.count(in: inner, step: 3) { $0.isStripe }, 0, "失败时不画任何图")
        let total = pixels.count(in: inner, step: 3) { _ in true }
        let filled = pixels.count(in: inner, step: 3) { $0.near(placeholder, tolerance: 6) }
        XCTAssertGreaterThanOrEqual(Double(filled), Double(total) * 0.95,
                                    "失败时头图框基本都是 background.placeholder 占位底（brief §2.2：至多一个「商品图」字样）")
    }

    // MARK: - S2-4-5 价格字段有值 + 金额未知（specs/product-visual-extra-cards.json）

    /// BR-PRICE-08：amount_unknown（拼多多直链）「不显示任何价格与返利金额，显示『可返利，金额以订单为准』，按钮『去购买』」。
    /// 卡上价格字段故意有值（¥15.34 / ¥3 / ¥12.34），锁住「有值也不显示」；对照的正常 pdd 卡先验价格测量确实会上报。
    func testAmountUnknownHidesEvenPresentPricesAndShowsUnknownRebate() async throws {
        try A11yTree.enable(self)
        let normal = try await open("pdd_coupon", statuses: ["pdd": "on"]).0
        XCTAssertNotNil(normal.probes["product.amount.price"], "前提：正常 pdd 卡上报主价测量")

        let card = try ProductVisualCards.card("pdd_amount_unknown_priced")
        XCTAssertEqual(card["final_price_fen"] as? Int, 1234, "前提：fixture 价格字段有值")
        let page = try await open("pdd_amount_unknown_priced", statuses: ["pdd": "on"]).0
        XCTAssertTrue(page.probes.records.values.filter { $0.role == "amount-part" }.isEmpty,
                      "金额未知：不显示任何价格与返利金额（价格字段有值也不显示，不补 0、不推算）")
        for id in ["product.card", "product.rebateTag", "product.title"] {
            XCTAssertNotNil(page.probes[id], "金额未知：仍显示 \(id)（返利位写「可返利，金额以订单为准」）")
        }
        let button = try XCTUnwrap(page.probes["product.buy.label"], "缺 product.buy.label")
        // #24 test-change（FU-X-CTA-KEY-DRIFT-ios 升锁 a89c1ec3a）：契约 btn.buy 新值「购买」（原「去购买」），判据不变
        XCTAssertEqual(button.text, "购买", "按钮「购买」，不拼任何金额")
        try assertFirstScreenOmitsSecondary(page, card: card, name: "金额未知")
        // 金额未知要不要说明入口还没定；有就必须能打开，且不能露出金额
        if try hasNode(ProductDetailEntry.rebateInfo, on: page) {
            let info = try await openSecondary(ProductDetailEntry.rebateInfo, on: page)
            XCTAssertEqual(info.numbers, [], "说明里也不能露出金额")
        }
    }
}

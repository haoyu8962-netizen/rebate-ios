@testable import Couli
import Foundation
import SnapshotTesting
import SwiftUI
import UIKit
import XCTest

/// APP-06v-a 详情页主体的整页基准（brief §2.9、§5）：真实 App 组装、visualCards 同一份数据、与画板同宽同高（390 × 956；下架 844）。
/// 名字与 Android `app/src/test/snapshots/product-v/` 同名，便于三端对照。默认只比对（缺图失败）；`TEST_RUNNER_COULI_RECORD_SNAPSHOTS=1`
/// 只录缺图（`.missing`），不覆盖已有基准。
@MainActor
final class ProductVisualSnapshotTests: ProductVisualTestCase {
    struct Shot {
        let name: String
        var card: String?
        var reply: ProductVisualHost.Reply?
        var statuses: [String: String] = [:]
        var canvas = ProductVisualHost.Canvas()
        var expectImage = true
        var cancellation: ProductRecheck?
        var offShelfAction: String?
    }

    /// 有稿浅色：正常、京东、比价取消后、三张取消后卡面、下架；pdd / 预售无稿。
    func testArtboardStatesLight() async throws {
        try await run([
            Shot(name: "Product-v2-light", card: "tb_coupon_range"),
            Shot(name: "ProductJd-light", card: "jd_no_coupon_single"),
            Shot(name: "state-pdd-light", card: "pdd_coupon", statuses: ["pdd": "on"]),
            Shot(name: "state-presale-light", card: "presale"),
            Shot(name: "ProductPriceCompareCancelled-v2-light", cancellation: .compare),
            Shot(name: "ProductRebateGoneCancelled-v2-light", cancellation: .rebate),
            Shot(name: "ProductPriceChangedCancelled-v2-light", cancellation: .price),
            Shot(name: "ProductPriceChangedRebateGoneCancelled-v2-light", cancellation: .priceRebate),
            Shot(name: "ProductOffShelf-v3-light", card: "tb_off_shelf", canvas: .init(height: 844),
                 expectImage: false, offShelfAction: "搜相似商品"),
        ])
    }

    /// 深色定稿（ProductDark 只对上部 956；下架深色 844）与页面级状态深色抽样。
    func testDarkArtboards() async throws {
        try await run([
            Shot(name: "ProductDark-dark", card: "tb_coupon_range", canvas: .init(dark: true)),
            Shot(name: "ProductOffShelfDark-dark", card: "tb_off_shelf", canvas: .init(height: 844, dark: true),
                 expectImage: false, offShelfAction: "搜相似商品"),
            Shot(name: "state-loading-dark", reply: .hold, canvas: .init(dark: true), expectImage: false),
            Shot(name: "state-error-dark", reply: .error(50001), canvas: .init(dark: true), expectImage: false),
        ])
    }

    /// 无稿状态（按 ProductCardDegrade-v2 文案与配色推导，compare 写「无稿，按令牌推导」）。
    func testDerivedStates() async throws {
        try await run([
            Shot(name: "state-amount-unknown-light", card: "amount_unknown", statuses: ["pdd": "on"]),
            // v2（评审 r1 S2-4-5）：有价格 + 金额未知（specs/product-visual-extra-cards.json）
            Shot(name: "state-amount-unknown-priced-light", card: "pdd_amount_unknown_priced", statuses: ["pdd": "on"]),
            Shot(name: "state-price-unavailable-light", card: "price_unavailable"),
            Shot(name: "state-stale-light", card: "stale"),
            Shot(name: "state-ad-label-light", card: "ad_label"),
            Shot(name: "state-guest-light", card: "login_required"),
            Shot(name: "state-maintenance-light", card: "tb_coupon_range", statuses: ["taobao": "maintenance"]),
            Shot(name: "state-not-launched-light", card: "tb_coupon_range", statuses: ["taobao": "not_launched"]),
        ])
    }

    /// 页面级状态（§2.7）：加载骨架、通用错误（trace6）、30143、进页即下架（G-D05）。
    func testPageStatesLight() async throws {
        try await run([
            Shot(name: "state-loading-light", reply: .hold, expectImage: false),
            Shot(name: "state-error-light", reply: .error(50001), expectImage: false),
            Shot(name: "state-ref-expired-light", reply: .error(30143), expectImage: false),
            Shot(name: "state-off-shelf-entry-light", reply: .error(30141), expectImage: false,
                 offShelfAction: "用商品名搜索"),
        ])
    }

    /// 适配（§4.4、§4.5）：≥200% × 390 / 320（AX3）、840 大屏。
    func testAdaptation() async throws {
        let ax = DynamicTypeSize.accessibility3
        try await run([
            Shot(name: "Product-v2-font200-w390-light", card: "tb_coupon_range", canvas: .init(size: ax)),
            Shot(name: "ProductDark-font200-w390-dark", card: "tb_coupon_range", canvas: .init(dark: true, size: ax)),
            Shot(name: "Product-v2-font200-w320-light", card: "tb_coupon_range", canvas: .init(width: 320, size: ax)),
            Shot(
                name: "ProductJd-font200-w320-light",
                card: "jd_no_coupon_single",
                canvas: .init(width: 320, size: ax)
            ),
            Shot(name: "Product-v2-w840-light", card: "tb_coupon_range", canvas: .init(width: 840)),
        ])
    }

    // MARK: - 执行

    private func run(_ shots: [Shot], file: StaticString = #filePath, testName: String = #function,
                     line: UInt = #line) async throws {
        for shot in shots {
            try await take(shot, file: file, testName: testName, line: line)
        }
    }

    /// 这三张卡由 getProduct 首次返回时，整页进入纠错。沿用真实截图宿主检查，无需为相同纠错页增建三份基准。
    func testInitialNoRebateCardsSkipImagesAndShowSearch() async throws {
        try A11yTree.enable(self)
        for scenario in [ProductRecheck.compare, .rebate, .priceRebate] {
            let card = try ProductVisualCards.screenshotCard(scenario.expectedCard)
            let statuses = scenario == .compare ? ["pdd": "on"] : [:]
            let (page, _) = try await open(card: card, statuses: statuses, expectImage: false)
            try assertEntryCorrection(page, reason: "这件商品暂无返利", action: "搜相似商品")
        }
    }

    private func assertEntryCorrection(_ page: ProductVisualHost, reason: String, action: String) throws {
        let window = try XCTUnwrap(page.window)
        let elements = A11yTree.elements(window)
        XCTAssertTrue(elements.contains { $0.label == reason }, A11yTree.dump(elements))
        let actions = elements.filter { $0.isButton && $0.label == action }
        XCTAssertEqual(actions.count, 1, A11yTree.dump(elements))
        XCTAssertFalse(try XCTUnwrap(actions.first).traits.contains(.notEnabled))
        let search = try page.probes.rect("product.recovery.search")
        XCTAssertFalse(search.isEmpty)
        assertInside(search, window.bounds, "纠错按钮必须可见")
        XCTAssertTrue(ProductVisualImages.served.isEmpty, "纠错页不能请求商品图")
        XCTAssertTrue(page.probes.ids(prefix: "product.amount").isEmpty)
        for id in ["product.hero", "product.card", "product.title", "product.buy", "product.bottomBar",
                   "product.priceTrend.toggle", "product.compareReason"] {
            XCTAssertNil(page.probes[id], "进页即不可购买，不能显示 \(id)")
        }
    }

    private func capture(_ shot: Shot, file: StaticString, line: UInt) async throws -> (ProductVisualHost, UIImage) {
        if let cancellation = shot.cancellation {
            return try await openAfterCancellation(cancellation, canvas: shot.canvas, file: file, line: line)
        }
        if let id = shot.card {
            return try await open(card: ProductVisualCards.screenshotCard(id), statuses: shot.statuses,
                                  canvas: shot.canvas, expectImage: shot.expectImage, file: file, line: line)
        }
        return try await openState(try XCTUnwrap(shot.reply), canvas: shot.canvas, file: file, line: line)
    }

    private func take(_ shot: Shot, file: StaticString, testName: String, line: UInt) async throws {
        if shot.offShelfAction != nil {
            try A11yTree.enable(self)
        }
        let (page, image) = try await capture(shot, file: file, line: line)
        if let action = shot.offShelfAction {
            try assertEntryCorrection(page, reason: "商品已下架", action: action)
        }
        XCTAssertEqual(image.size, CGSize(width: shot.canvas.width, height: shot.canvas.height),
                       "\(shot.name)：画布尺寸", file: file, line: line)
        if shot.expectImage {
            XCTAssertTrue(ProductVisualImages.served.contains { $0.contains("/product-v/") },
                          "\(shot.name)：没有请求商品测试位图，不能录空白页", file: file, line: line)
        }
        withSnapshotTesting(record: ProcessInfo.processInfo
            .environment["COULI_RECORD_SNAPSHOTS"] == "1" ? .missing : .never) {
                assertSnapshot(of: image, as: .image(precision: 0.99, perceptualPrecision: 0.98), named: shot.name,
                               file: file, testName: testName, line: line)
            }
    }
}

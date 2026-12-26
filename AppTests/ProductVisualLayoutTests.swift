@testable import Couli
import DesignSystem
import Foundation
import SwiftUI
import UIKit
import XCTest

/// APP-06v-a 详情页主体：头图（contain、比例、去色）、推广角标、价格大卡（比价原因行、下架原位置灰）、口径块图标。
/// 全部读生产组件上报的实际框（§2 测量桥）与真实渲染像素；先验正常态再验变化态，防止「测量没报」让反向断言空过。
@MainActor
final class ProductVisualLayoutTests: ProductVisualTestCase {
    /// 画板 Product-v2：头图框 358 × 264（含 1 描边），390 宽页面左右各 16。
    static let heroRatio: CGFloat = 264.0 / 358.0

    // MARK: - 头图（§2.2，GUIDE §6「详情头图完整显示 contain」）

    func testHeroKeepsArtboardRatioAndContainsWholeImageLight() async throws {
        try await assertHeroContains(dark: false)
    }

    func testHeroContainsWholeImageDark() async throws {
        try await assertHeroContains(dark: true)
    }

    private func assertHeroContains(dark: Bool) async throws {
        let (page, image) = try await open("tb_coupon_range", canvas: .init(dark: dark))
        let hero = try page.probes.rect("product.hero")
        assertNear(hero.minX, 16, 0.5, "头图左边距 16")
        assertNear(hero.width, 358, 0.5, "头图宽 = 390 − 2 × 16")
        assertNear(hero.height, hero.width * Self.heroRatio, 1, "头图高宽比按画板 358 × 264")
        let placeholder = ProductVisualPixels.RGB(CouliColor.backgroundPlaceholder, dark: dark)
        XCTAssertEqual(
            ProductVisualJudge.containProblems(ProductVisualPixels(image), hero: hero, placeholder: placeholder),
            [],
            "头图完整显示（contain）+ 占位底留边（判据自证见 ProductVisualOracleTests）"
        )
        XCTAssertEqual(ProductVisualImages.served.filter { $0.hasSuffix("/product-v/milk.png") }.count, 1,
                       "单图（G-D03）：只请求契约 image 一张，不做轮播")
    }

    // #24 test-change：D-31、D-35 c。初查下架只留提示与搜相似，复核时才下架另测标题与问 AI。

    func testInitialOffShelfHidesEveryAmountBenefitAndTitle() async throws {
        let normal = try await open("tb_coupon_range").0
        // #24 test-change：BR-PRICE-04/09、B4-02。券前价移入明细，正常正文不再出现预估返后价或重复标签。
        for id in ["product.card", "product.amount.price", "product.coupon",
                   "product.amount.rebate.min", "product.amount.rebate.max",
                   "product.rebateTag", "product.info", "product.title"] {
            XCTAssertNotNil(normal.probes[id], "正常态必须上报 \(id)（下架隐藏断言的前提）")
        }
        for id in ["product.amount.before", "product.amount.coupon", "product.amount.estNet", "product.benefitTags",
                   "product.fetchedAt", "product.disclaimer"] {
            XCTAssertNil(normal.probes[id], "正常态不重复显示 \(id)")
        }
        XCTAssertEqual(normal.probes["product.coupon"]?.text, "¥10 券")
        XCTAssertNil(normal.probes["product.offShelf"], "正常态没有「商品已下架」胶囊")

        let source = try ProductVisualCards.card("tb_off_shelf")
        XCTAssertEqual(source["final_price_fen"] as? Int, 4678, "前提：下架 fixture 保留旧金额，不能靠空数据通过")
        XCTAssertEqual(source["benefit_tags"] as? [String], ["有券"], "前提：下架 fixture 保留优惠标签")
        let page = try await open(card: source, expectImage: false).0
        for id in [
            "product.amount.price",
            "product.amount.before",
            "product.amount.coupon",
            "product.amount.rebate.min",
            "product.amount.rebate.max",
            "product.amount.estNet",
            "product.rebateTag",
            "product.benefitTags",
            "product.disclaimer",
            "product.compareReason",
            "product.coupon",
            "product.info",
        ] {
            XCTAssertNil(page.probes[id], "下架不显示 \(id)（金额、返利、预估返后、优惠标签、口径块整块不显示）")
        }
        try assertInitialStop(page)
    }

    private func assertInitialStop(_ page: ProductVisualHost) throws {
        for id in ["product.card", "product.hero", "product.title", "product.stopped.title", "product.offShelf",
                   "product.amount.price", "product.amount.rebate.min", "product.amount.rebate.max", "product.info",
                   "product.compareReason", "product.coupon", "product.buy", "product.askAI",
                   "product.bottomBar.content"] {
            XCTAssertNil(page.probes[id], id)
        }
        let reason = try page.probes.rect("product.stopped.reason")
        let action = try page.probes.rect("product.stopped.similar")
        XCTAssertLessThan(reason.maxY, action.minY)
        XCTAssertGreaterThanOrEqual(action.height, 44 - 0.5)
        XCTAssertGreaterThanOrEqual(action.width, 44 - 0.5)
    }

    func testOffShelfDoesNotLoadOrShowHeroInLightAndDark() async throws {
        for dark in [false, true] {
            let (normal, normalImage) = try await open("tb_coupon_range", canvas: .init(dark: dark))
            let normalHero = try normal.probes.rect("product.hero").insetBy(dx: 2, dy: 2)
            XCTAssertGreaterThan(ProductVisualPixels(normalImage).count(in: normalHero) { $0.saturation > 0.5 }, 5000)
            let card = try ProductVisualCards.screenshotCard("tb_off_shelf")
            let (page, _) = try await open(card: card, canvas: .init(dark: dark), expectImage: false)
            try assertInitialStop(page)
            XCTAssertNil(page.probes["product.hero"])
        }
    }

    // MARK: - 推广角标（G-D04，BR-TEXT-17）

    func testAdLabelIsVerbatimAtHeroTopLeft8AndNullDrawsNothing() async throws {
        let plain = try await open("tb_coupon_range").0
        XCTAssertNotNil(plain.probes["product.hero"], "前提：头图有测量")
        XCTAssertNil(plain.probes["product.adLabel"], "ad_label 为 null 不画角标、不补「推广」")

        let page = try await open("ad_label").0
        let hero = try page.probes.rect("product.hero")
        let label = try XCTUnwrap(page.probes["product.adLabel"], "ad_label 非 null 必须原样角标")
        XCTAssertEqual(label.text, "广告 · 平台原文", "原样显示，不 trim、不换字、不写死「推广」")
        assertNear(label.rect.minX - hero.minX, 8, 1, "角标距头图左 8")
        assertNear(label.rect.minY - hero.minY, 8, 1, "角标距头图上 8")
        assertInside(label.rect, hero, "角标在头图内")
    }

    /// 旧卡带 price_compare 或改价后的旧字段也不能让用户购买初次查询已无返利的商品。
    func testInitialNoRebateWithOrWithoutLegacyCauseOffersOnlySimilar() async throws {
        for id in ["pdd_price_compare", "tb_rebate_gone", "tb_price_changed_rebate_gone"] {
            let card = try ProductVisualCards.screenshotCard(id)
            XCTAssertEqual(card["rebate_basis"] as? String, "no_rebate")
            let page = try await open(card: card, statuses: ["pdd": "on"], expectImage: false).0
            try assertInitialStop(page)
        }
    }

    // MARK: - 口径块（§2.5：入账说明行是钟表图标）

    func testDisclaimerLinesUseInfoAndCreditLineDrawsClock() async throws {
        for (id, dark, count) in [("tb_coupon_range", false, 2), ("jd_no_coupon_single", false, 3),
                                  ("tb_coupon_range", true, 2)] {
            // #24 test-change：第 4 批详情将口径块移入点击弹出的面板，沿用原有颜色和图标像素判据。
            let page = try await open(id, canvas: .init(dark: dark)).0
            XCTAssertNil(page.probes["product.disclaimer"])
            XCTAssertGreaterThanOrEqual(try page.probes.rect("product.info").height, 44)
            let (image, probes) = try await disclosure(id, dark: dark)
            let icons = probes.ids(prefix: "product.disclaimer.icon.")
            XCTAssertEqual(icons.count, count, "\(id)：口径块每行左侧一个图标（price_basis…+ 入账说明）")
            guard icons.count == count else { continue }
            let pixels = ProductVisualPixels(image)
            let background = ProductVisualPixels.RGB(CouliColor.backgroundMuted, dark: dark)
            // 临时面板在取参考图前已关闭；先成组保留这一次渲染的实测坐标。
            let frames = try icons.map { try probes.rect($0) }
            for (index, rect) in frames.enumerated() {
                assertNear(rect.width, 16, 1, "\(id)：口径行图标 16")
                let actual = ProductVisualIconProbe.ink(pixels, in: rect, background: background)
                let refs = await ProductVisualIconProbe.references(size: rect.size, dark: dark)
                let clock = refs[.clock] ?? []
                let info = refs[.info] ?? []
                let toClock = ProductVisualIconProbe.difference(actual, clock)
                let toInfo = ProductVisualIconProbe.difference(actual, info)
                let last = index == count - 1
                XCTAssertTrue(last ? toClock < toInfo : toInfo < toClock,
                              "\(id) 第 \(index) 行应画 \(last ? "钟表（入账说明）" : "i（口径句）")：离钟表 \(toClock)，离 i \(toInfo)")
            }
        }
    }

    func testZeroRebateKeepsPriceBasisLineButNoCreditLine() async throws {
        let card = try ProductVisualCards.screenshotCard("tb_rebate_gone")
        let page = try await open(card: card, expectImage: false).0
        try assertInitialStop(page)
        XCTAssertNil(page.probes["product.disclaimer"])
        let (_, probes) = try await disclosure("tb_rebate_gone", dark: false)
        XCTAssertEqual(probes.ids(prefix: "product.disclaimer.icon.").count, 1,
                       "零返利不显示入账说明（APP-06a 入账规则优先于画板样例，fixture notes）")
    }

    private func disclosure(_ id: String, dark: Bool) async throws -> (UIImage, ProductVisualProbes) {
        let card = try ProductVisualCards.screenshotCard(id)
        let texts = AppSearchTexts()
        let mapped = ProductCardMapper.map(card, texts: texts.text)
        let lines = ProductDisclaimers.details(mapped, priceUnavailable: ProductCardMapper.priceUnavailable(card),
                                               settle: texts.text("product.settle_note"))
        return await ProductVisualRender.standalone(ProductDetailDisclaimer(lines: lines),
                                                    size: CGSize(width: 358, height: 300), dark: dark)
    }
}

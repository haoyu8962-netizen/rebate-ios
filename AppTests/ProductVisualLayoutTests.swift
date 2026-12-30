@testable import Couli
import DesignSystem
import Foundation
import SwiftUI
import UIKit
import XCTest

/// APP-06v-a 详情页主体：头图、推广角标、进页纠错、购买复核后的比价原因行和口径图标。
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

    // MARK: - 进页即下架或无返利（D-31）；购买后才发生的变化由下方复核用例独立覆盖。

    private let offerProbes = [
        "product.hero", "product.card", "product.amount.price", "product.amount.rebate.min",
        "product.amount.rebate.max", "product.rebateTag", "product.title", "product.buy",
    ]
    /// R4 起只在优惠说明里显示（券前、券额）或详情已不再显示（预估返后、「有券」标签、常驻口径）；纠错页仍一律不许出现。
    private let secondaryProbes = [
        "product.amount.before", "product.amount.coupon", "product.amount.estNet", "product.benefitTags",
        "product.disclaimer",
    ]

    func testOffShelfHidesEntireOfferAndProvidesReachableCorrection() async throws {
        try A11yTree.enable(self)
        let normal = try await open("tb_coupon_range").0
        for id in offerProbes {
            XCTAssertNotNil(normal.probes[id], "正常态必须上报 \(id)，避免未接测量时只靠反向断言通过")
        }
        // 移到优惠说明的测量同样先证明接上了，再验纠错页没有
        let coupon = try await openSecondary(ProductDetailEntry.coupon, marker: ProductDetailEntry.couponSheet,
                                             on: normal)
        XCTAssertNotNil(normal.probes["product.amount.before"])
        XCTAssertNotNil(normal.probes["product.amount.coupon"])
        try await closeSecondary(coupon, on: normal)
        XCTAssertNil(normal.probes["product.recovery.search"])

        let source = try ProductVisualCards.screenshotCard("tb_off_shelf")
        XCTAssertEqual(source["final_price_fen"] as? Int, 4678, "下架 fixture 保留旧金额")
        XCTAssertEqual(source["benefit_tags"] as? [String], ["有券"], "下架 fixture 保留优惠标签")
        let page = try await open(card: source, expectImage: false).0
        try await checkCorrection(page, reason: "商品已下架", title: try XCTUnwrap(source["title"] as? String))
    }

    func testInitialNoRebateAndBare30141DoNotExposePriceOrBuy() async throws {
        try A11yTree.enable(self)
        let source = try ProductVisualCards.screenshotCard("tb_rebate_gone")
        let page = try await open(card: source, expectImage: false).0
        try await checkCorrection(page, reason: "这件商品暂无返利", title: try XCTUnwrap(source["title"] as? String))

        let error = try await openState(.error(30141), canvas: .init(width: 320, size: .accessibility3)).0
        try await checkCorrection(error, reason: "商品已下架", title: nil)
    }

    private func checkCorrection(_ page: ProductVisualHost, reason: String, title: String?) async throws {
        let window = try XCTUnwrap(page.window)
        let elements = A11yTree.elements(window)
        let text = try XCTUnwrap(elements.first { $0.label == reason }, A11yTree.dump(elements))
        let actions = elements.filter { $0.isButton && $0.label == (title == nil ? "用商品名搜索" : "搜相似商品") }
        XCTAssertEqual(actions.count, 1, A11yTree.dump(elements))
        let action = try XCTUnwrap(actions.first)
        XCTAssertFalse(action.traits.contains(.notEnabled))
        let hit = try page.probes.rect("product.recovery.search")
        assertInside(hit, window.bounds, "纠错按钮必须在可视范围内")
        XCTAssertGreaterThanOrEqual(hit.width, 44 - 0.01)
        XCTAssertGreaterThanOrEqual(hit.height, 44 - 0.01)
        XCTAssertLessThanOrEqual(text.frame.maxY, action.frame.minY + 0.5)
        for id in offerProbes + secondaryProbes + [
            "product.compareReason",
            "product.askAI",
            "product.share",
            "product.priceTrend.toggle",
        ] {
            XCTAssertNil(page.probes[id], "进页即不可买时不显示 \(id)")
        }
        XCTAssertTrue(page.probes.ids(prefix: "product.amount").isEmpty)
        for id in [ProductDetailEntry.coupon, ProductDetailEntry.rebateInfo] {
            XCTAssertFalse(try hasNode(id, on: page), "进页即不可买时没有说明入口 \(id)")
        }
        XCTAssertTrue(ProductVisualImages.served.isEmpty, "不请求已被隐藏的商品图")
        for term in ["全脂纯牛奶", "46.78", "56.78", "1.23", "2.34", "45.55", "有券", "购买", "价格走势"] {
            XCTAssertFalse(elements.contains { $0.label.contains(term) }, "纠错页不能读出 \(term)")
        }
        let router = page.fixture.routing.router
        XCTAssertTrue(A11yTree.activate(action))
        for _ in 0..<40 where router.path.last?.route != "Search" {
            try await Task.sleep(for: .milliseconds(50))
        }
        let next = try XCTUnwrap(router.path.last)
        XCTAssertEqual(next.route, "Search")
        XCTAssertEqual(next.params["q"]?.stringValue, title)
        XCTAssertEqual(next.params["platform"]?.stringValue, "taobao")
        XCTAssertEqual(router.path.dropLast().last?.id, page.destination.id)
    }

    func testOffShelfDoesNotFetchOrRenderHeroInLightOrDark() async throws {
        let source = try ProductVisualCards.screenshotCard("tb_off_shelf")
        for dark in [false, true] {
            let (normal, normalImage) = try await open("tb_coupon_range", canvas: .init(dark: dark))
            let hero = try normal.probes.rect("product.hero").insetBy(dx: 2, dy: 2)
            XCTAssertGreaterThan(ProductVisualPixels(normalImage).count(in: hero) { $0.saturation > 0.5 }, 5000,
                                 "前提：正常态头图有彩色（dark=\(dark)）")
            let (page, image) = try await open(card: source, canvas: .init(dark: dark), expectImage: false)
            XCTAssertNil(page.probes["product.hero"])
            XCTAssertNil(page.probes["product.card"])
            XCTAssertFalse(try page.probes.rect("product.recovery.search").isEmpty)
            XCTAssertTrue(ProductVisualImages.served.isEmpty, "下架进页不应发图请求")
            XCTAssertEqual(ProductVisualPixels(image).count(in: hero, step: 3) { $0.isStripe }, 0,
                           "旧头图位置不应绘制任何测试位图（dark=\(dark)）")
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

    // MARK: - 比价无返利原因行（§2.3，ProductPriceCompareCancelled-v2）

    func testCompareReasonSitsInCardAtRebatePositionWith32VisualRowAnd44Hit() async throws {
        let gone = try await openRecheckedProduct(compare: false)
        XCTAssertNotNil(gone.probes["product.rebateTag"], "前提：零返利卡显示「暂无返利」灰标签")
        XCTAssertNil(gone.probes["product.compareReason"], "非比价卡没有原因行")

        let page = try await openRecheckedProduct(compare: true)
        let card = try page.probes.rect("product.card")
        let row = try page.probes.rect("product.compareReason")
        let capsule = try page.probes.rect("product.compareReason.capsule")
        let similar = try page.probes.rect("product.similar")
        let price = try page.probes.rect("product.amount.price")
        let title = try page.probes.rect("product.title")
        assertInside(row, card, "原因行在价格大卡内（去掉卡外独立行）")
        XCTAssertLessThanOrEqual(price.maxY, row.minY + 0.5, "原因行在主价之下（返利标签的位置）")
        XCTAssertLessThanOrEqual(row.maxY, title.minY + 0.5, "原因行在来源 + 标题之上")
        XCTAssertNil(page.probes["product.rebateTag"], "原因行替代返利标签，不再另画「暂无返利」")
        assertNear(capsule.height, 32, 2, "灰胶囊高 32（画板 height: 32px）")
        assertNear(row.height, 32, 2, "视觉行高 32：44 命中区不得撑高行（Android 评审 r1 S2-1）")
        XCTAssertGreaterThanOrEqual(similar.width, 44 - 0.01, "【看看相似商品】命中宽 ≥ 44")
        XCTAssertGreaterThanOrEqual(similar.height, 44 - 0.01, "【看看相似商品】命中高 ≥ 44")
        assertNear(similar.midY, row.midY, 2, "命中区上下对称扩展，文字与胶囊同一行居中")
        XCTAssertGreaterThanOrEqual(similar.minX, capsule.maxX - 0.5, "命中区不压在胶囊上")
        for other in ["product.askAI", "product.buy"] {
            if let rect = page.probes[other]?.rect {
                assertDisjoint(similar, rect, "【看看相似商品】命中区与 \(other) 不重叠")
            }
        }
    }

    // MARK: - 口径与入账说明（BR-PRICE-03 细则：不常驻；入账句首屏与二级页都不出现）

    /// 原用例锁「常驻口径块每行图标、入账行画钟表」。规则已废，反过来锁首屏没有这一块、二级页也不再画入账那一行。
    func testBasisBlockLeavesFirstScreenAndCreditLineIsShownNowhere() async throws {
        try A11yTree.enable(self)
        for (id, dark) in [("tb_coupon_range", false), ("jd_no_coupon_single", false), ("tb_coupon_range", true)] {
            let card = try ProductVisualCards.screenshotCard(id)
            let page = try await open(card: card, canvas: .init(dark: dark)).0
            try assertFirstScreenOmitsSecondary(page, card: card, name: "\(id)（dark=\(dark)）")
            XCTAssertTrue(page.probes.ids(prefix: "product.disclaimer").isEmpty, "\(id)：首屏没有口径块及其图标")
            // 入账句、预估返后、取价时间由 openSecondary 拦
            let image = try await openSecondary(ProductDetailEntry.rebateInfo, on: page).image
            // 二级页若沿用口径块并上报图标，仍按墨迹形状核对：只能是 i，不能有入账行的钟表
            let pixels = ProductVisualPixels(image)
            for icon in page.probes.ids(prefix: "product.disclaimer.icon.") {
                let rect = try page.probes.rect(icon)
                assertNear(rect.width, 16, 1, "\(id)：说明行图标 16")
                let background = pixels.color(at: CGPoint(x: rect.minX - 3, y: rect.midY))
                let actual = ProductVisualIconProbe.ink(pixels, in: rect, background: background)
                let refs = await ProductVisualIconProbe.references(size: rect.size, dark: dark)
                let toClock = ProductVisualIconProbe.difference(actual, refs[.clock] ?? [])
                let toInfo = ProductVisualIconProbe.difference(actual, refs[.info] ?? [])
                XCTAssertLessThan(toInfo, toClock, "\(id) \(icon) 应画 i：离钟表 \(toClock)，离 i \(toInfo)")
            }
        }
    }

    func testZeroRebateShowsNeitherBasisBlockNorCreditLine() async throws {
        let page = try await openRecheckedProduct(compare: false)
        let card = try ProductVisualCards.screenshotCard("tb_rebate_gone")
        try assertFirstScreenOmitsSecondary(page, card: card, name: "复核后零返利")
        XCTAssertNotNil(page.probes["product.rebateTag"], "零返利仍写明「暂无返利」")
        // 零返利要不要说明入口还没定；有就必须能打开，且不写金额、不写入账
        if try hasNode(ProductDetailEntry.rebateInfo, on: page) {
            let info = try await openSecondary(ProductDetailEntry.rebateInfo, on: page)
            XCTAssertEqual(info.numbers, [], info.text)
        }
    }
}

extension ProductVisualTestCase {
    enum ProductRecheck: String {
        case compare, rebate, price
        case priceRebate = "price_rebate"

        var expectedCard: String {
            switch self {
            case .compare: "pdd_price_compare"
            case .rebate: "tb_rebate_gone"
            case .price: "tb_price_changed"
            case .priceRebate: "tb_price_changed_rebate_gone"
            }
        }

        var dialog: String {
            switch self {
            case .compare: "purchase.compare"
            case .rebate: "purchase.rebateGone"
            case .price, .priceRebate: "purchase.priceChanged"
            }
        }
    }

    func openRecheckedProduct(compare: Bool,
                              canvas: ProductVisualHost.Canvas = .init()) async throws -> ProductVisualHost {
        try await openAfterCancellation(compare ? .compare : .rebate, canvas: canvas).0
    }

    /// 购买后卡面由真实 open 响应更新。进页直接回零返利会进入纠错页，不能用来代替复核分支。
    func openAfterCancellation(_ scenario: ProductRecheck, canvas: ProductVisualHost.Canvas,
                               file: StaticString = #filePath,
                               line: UInt = #line) async throws -> (ProductVisualHost, UIImage) {
        try A11yTree.enable(self)
        let compare = scenario == .compare
        let card = try ProductVisualCards.screenshotCard(compare ? "pdd_coupon" : "tb_coupon_range")
        let page = try await open(card: card, statuses: compare ? ["pdd": "on"] : [:], canvas: canvas,
                                  file: file, line: line).0
        let window = try XCTUnwrap(page.window)
        let buy = try XCTUnwrap(A11yTree.elements(window).first { $0.isButton && $0.id == "product.buy" })
        XCTAssertFalse(buy.traits.contains(.notEnabled))
        XCTAssertNil(page.probes["product.compareReason"])
        XCTAssertFalse(try page.probes.rect("product.amount.price").isEmpty)
        let link = try XCTUnwrap(card["link_id"] as? String)
        let path = "/v1/links/\(link)/open"
        let expected = try ProductVisualCards.screenshotCard(scenario.expectedCard)
        try stubRecheck(scenario, path: path, expected: expected)
        XCTAssertTrue(A11yTree.activate(buy))
        try await dismissRecheck(in: window, scenario: scenario)
        let stable = await page.stableImage(expectImage: true, file: file, line: line)
        let image = try XCTUnwrap(stable)
        XCTAssertTrue(page.window === window, "复核后不能靠重新挂窗直读目标卡片")
        XCTAssertEqual(AppStubProtocol.requests.filter { $0.path == path }.count, 1, "复核与关闭只请求一次 open")
        XCTAssertNil(page.probes["product.recovery.search"])
        for id in ["product.hero", "product.card", "product.amount.price", "product.title", "product.buy"] {
            XCTAssertFalse(try page.probes.rect(id).isEmpty, "复核后保留 \(id)")
        }
        let price = try XCTUnwrap(expected["final_price_fen"] as? Int)
        XCTAssertEqual(page.probes["product.amount.price"]?.text, CouliFormat.money(fen: Int64(price)))
        XCTAssertEqual(page.probes["product.compareReason"] != nil, compare)
        let cta = try XCTUnwrap(page.probes["product.buy.label"]?.text)
        if scenario == .price {
            XCTAssertTrue(cta.hasPrefix("领券购买"), cta)
            XCTAssertNotNil(page.probes["product.amount.rebate.min"])
        } else {
            XCTAssertEqual(cta, "去购买（无返利）")
            XCTAssertNil(page.probes["product.amount.rebate.min"])
        }
        return (page, image)
    }

    private func stubRecheck(_ scenario: ProductRecheck, path: String, expected: [String: Any]) throws {
        let purchase = try XCTUnwrap(ProductVisualCards.root()["purchase"] as? [String: Any])
        let responses = try XCTUnwrap(purchase["responses"] as? [String: Any])
        var data = try XCTUnwrap(responses[scenario.rawValue] as? [String: Any])
        var jump = try XCTUnwrap(data["jump"] as? [String: Any])
        jump["expire_at"] = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        data["jump"] = jump
        data["quoted_at"] = expected["quoted_at"]
        if scenario == .price {
            // 单独改价画板的区间为 131–250 分，通用 price 向量沿用了旧区间 123–234 分。
            // 只派生本张图的假服务应答。CardPatch 按 open 的区间展示，详情补齐不能替换区间。
            data["new_rebate_min_fen"] = expected["rebate_min_fen"]
            data["new_rebate_max_fen"] = expected["rebate_max_fen"]
        }
        let body = ProductVisualCards.envelope(data)
        let detail = ProductVisualCards.envelope(expected)
        let empty = ProductVisualCards.envelope([:])
        AppStubProtocol.install { request in
            if request.path == path {
                return .json(status: 200, body: body)
            }
            if request.path.hasPrefix("/v1/products/") {
                return .json(status: 200, body: detail)
            }
            return .json(status: 200, body: empty)
        }
    }

    private func dismissRecheck(in window: UIWindow, scenario: ProductRecheck) async throws {
        let dialog = scenario.dialog
        let label = scenario == .compare ? "关闭" : "取消"
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: .seconds(6))
        while clock.now < end {
            let nodes = A11yTree.nodes(window)
            if nodes.contains(where: { $0.id == dialog }),
               let close = nodes.first(where: { $0.isElement && $0.isButton && $0.label == label }) {
                XCTAssertTrue(A11yTree.activate(close))
                try await waitForCancellation(in: window, dialog: dialog)
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("未出现 \(dialog) 的\(label)入口\n\(A11yTree.dump(A11yTree.elements(window)))")
    }

    /// 短暂的取消提示也能连续两帧一致。等它出现又消失，再截取消后保留的详情。
    private func waitForCancellation(in window: UIWindow, dialog: String) async throws {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: .seconds(6))
        var sawNotice = false
        while clock.now < end {
            let nodes = A11yTree.nodes(window)
            if nodes.contains(where: { $0.label.contains("已取消购买") }) {
                sawNotice = true
            } else if sawNotice, !nodes.contains(where: { $0.id == dialog }) {
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("未完成取消或提示未收起 \(dialog)\n\(A11yTree.dump(A11yTree.elements(window)))")
    }
}

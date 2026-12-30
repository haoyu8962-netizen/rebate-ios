@testable import Couli
import DesignSystem
import Foundation
import SwiftUI
import UIKit
import XCTest

/// APP-06v-a 底栏、加载骨架与适配（§2.6、§2.7、§4.4、§4.5，G-D13）。
@MainActor
final class ProductVisualAdaptTests: ProductVisualTestCase {
    // MARK: - 【问问 AI】与底栏（R4：入口横排在商品信息卡内，底栏只放购买；底栏外壳 §2.6 不变）

    func testAskAIIsInlineInCardAndBuyAloneFillsBottomBarAboveSafeArea() async throws {
        try A11yTree.enable(self)
        for canvas in [ProductVisualHost.Canvas(bottom: 34), .init(bottom: 0), .init(width: 320), Self.landscape()] {
            let name = "\(Int(canvas.width))×\(Int(canvas.height))，安全区 \(Int(canvas.bottom))"
            let page = try await open("tb_coupon_range", canvas: canvas).0
            try assertBuyFillsBar(page, canvas: canvas, name: name)
            try await scrollAskAIIntoView(page, name: name)
            try assertAskAIInCard(page, name: name)

            let icon = try page.probes.rect("product.askAI.icon")
            let label = try XCTUnwrap(page.probes["product.askAI.label"], "缺 product.askAI.label")
            assertNear(icon.width, 16, 1, "\(name)：【问问 AI】行内图标 16")
            assertNear(label.fontSize, 14, 0.5, "\(name)：【问问 AI】文字 14（footnote）")
            try assertAskAIOpensAgent(page, name: name)
        }
    }

    func testPriceTrendIsCollapsedAndUnimplementedControlsAreNotDrawn() async throws {
        let page = try await open("tb_coupon_range").0
        XCTAssertNotNil(page.probes["product.askAI"], "前提：底栏测量已上报")
        let toggle = try page.probes.rect("product.priceTrend.toggle")
        XCTAssertGreaterThanOrEqual(toggle.height, 44)
        XCTAssertNil(page.probes["product.priceTrend"], "价格走势必须等用户展开才画图")
        for id in ["product.favorite", "product.share", "product.searchSimilar"] {
            XCTAssertNil(page.probes[id], "\(id) 不在本任务（G-D01 / G-D02 / G-D06），不放点了没反应的假控件")
        }
        XCTAssertEqual(AppStubProtocol.requests.filter { $0.path.hasPrefix("/v1/products/") }.count, 1,
                       "只发一次 getProduct；不请求价格走势")
    }

    // MARK: - 大屏（§4.5）

    func testWideScreenCentersContentAndBottomBarAt600WithFullWidthSurface() async throws {
        let page = try await open("tb_coupon_range", canvas: .init(width: 840)).0
        let column = try page.probes.rect("product.content")
        let bar = try page.probes.rect("product.bottomBar")
        let barContent = try page.probes.rect("product.bottomBar.content")
        XCTAssertLessThanOrEqual(column.width, 600 + 0.5, "内容区限宽 600")
        assertNear(column.midX, 420, 1, "内容区水平居中")
        XCTAssertLessThanOrEqual(barContent.width, 600 + 0.5, "底栏内容限宽 600")
        assertNear(barContent.midX, 420, 1, "底栏内容居中")
        assertNear(bar.width, 840, 0.5, "底栏白底铺满 840 整宽")
        let hero = try page.probes.rect("product.hero")
        assertInside(hero, column, "头图在 600 列内")
    }

    // MARK: - 内容列与卡片不越出屏幕（v2，实现交回 T1 / 变异 M4）

    /// 金额「在卡内」不够：超长金额若不退档，会把价格大卡和内容列一起撑宽越出屏幕，金额仍在卡内（M4 漏网）。
    /// 这里直接锁住列与卡的外框：窄屏左右各留 16、不越窗口；宽屏 600 限宽且左右留白相等；卡、头图、金额段都在列内。
    func testColumnAndCardStayOnScreenWith16MarginsNarrowMaxTextAndWide() async throws {
        let cases: [(String, ProductVisualHost.Canvas)] = [
            ("long_amount", .init(width: 320, size: .accessibility5)),
            ("long_amount", .init(width: 320, size: .accessibility3)),
            ("tb_coupon_range", .init(width: 320, size: .accessibility5)),
            ("tb_coupon_range", .init(width: 840)),
            ("long_amount", .init(width: 840, size: .accessibility5)),
        ]
        for (id, canvas) in cases {
            let page = try await open(id, canvas: canvas).0
            try assertOnScreen(page, canvas: canvas, name: "\(id)@\(Int(canvas.width))/\(canvas.size)")
        }
    }

    /// 评审 r1 S1-1：退档不能取决于金额字形宽度的小数位（自确认回路）。按与页面同一字体（系统等宽数字粗体、largeTitle 曲线）
    /// 在最大字号下量候选金额的单行宽，挑出「小数部分 ≥ 0.5」与「最贴近整数」两种、且都超出可用宽的超长主价，各开一页验证不越界、不截断。
    func testExtremeAmountsStayOnScreenWhateverTheWidthFractionAtMaxText() async throws {
        let canvas = ProductVisualHost.Canvas(width: 320, size: .accessibility5)
        let picks = try Self.extremePrices(available: canvas.width - 64)
        XCTAssertNotNil(picks.half, "候选里要有单行宽小数部分 ≥ 0.5 的超长金额：\(picks.log)")
        XCTAssertNotNil(picks.whole, "候选里要有单行宽贴近整数（小数 < 0.1）的超长金额：\(picks.log)")
        XCTContext.runActivity(named: "候选金额宽度") { $0.add(XCTAttachment(string: picks.log)) }
        for fen in [picks.half, picks.whole].compactMap(\.self) {
            var card = try ProductVisualCards.card("long_amount")
            card["price_fen"] = fen
            card["final_price_fen"] = fen
            card["coupon_fen"] = 0
            card["est_net_price_fen"] = fen - 100
            let page = try await open(card: ProductVisualCards.today(card), canvas: canvas).0
            let price = try XCTUnwrap(page.probes["product.amount.price"], "缺主价测量")
            XCTAssertEqual(price.text, CouliFormat.money(fen: Int64(fen)), "主价就是这张卡的超长金额")
            try assertOnScreen(page, canvas: canvas, name: "主价 \(price.text)@320/AX5")
        }
    }

    // MARK: - 200% 字号（§4.4，G-D13）

    func testLargeTextAmountsAreWholeInsideCardAt390And320() async throws {
        for (id, width) in [("tb_coupon_range", CGFloat(390)), ("tb_coupon_range", 320), ("long_amount", 320)] {
            let page = try await open(id, canvas: .init(width: width, size: .accessibility3)).0
            let card = try page.probes.rect("product.card")
            let parts = page.probes.records.values.filter { $0.role == "amount-part" }
            // 券前价与券额的同一组判据在 ProductDetailFirstScreenTests（优惠说明，200% × 320）
            let expected = ["product.amount.price", "product.amount.rebate.min", "product.amount.rebate.max"]
            XCTAssertEqual(Set(parts.map(\.id)).intersection(expected).count, expected.count,
                           "\(id)@\(width)：金额段都要上报（\(expected)），实际 \(parts.map(\.id).sorted())")
            for id in ["product.amount.before", "product.amount.estNet"] {
                XCTAssertNil(page.probes[id], "首屏不显示 \(id)")
            }
            for part in parts {
                XCTAssertGreaterThan(part.naturalWidth, 0, "\(part.id)：须上报无约束自然宽度")
                XCTAssertGreaterThanOrEqual(part.rect.width, part.naturalWidth - 0.5,
                                            "\(id)@\(width) \(part.id)「\(part.text)」被截断或压缩")
                XCTAssertGreaterThan(part.fontSize, part.baseFontSize, "\(part.id)：字号随系统放大，不缩字")
                assertInside(part.rect, card, "\(id)@\(width) \(part.id) 在卡内（不越出卡片）")
            }
            for (lhs, rhs) in pairs(parts) {
                assertDisjoint(lhs.rect, rhs.rect, "\(id)@\(width) \(lhs.id) 与 \(rhs.id) 不重叠")
            }
        }
    }

    func testLargeTextKeepsAskAIInCardAndBuyTextWholeInBottomBar() async throws {
        try A11yTree.enable(self)
        let cases: [(String, ProductVisualHost.Canvas)] = [
            ("tb_coupon_range", .init(width: 390, size: .accessibility3)),
            ("tb_coupon_range", .init(width: 320, size: .accessibility3)),
            ("jd_no_coupon_single", .init(width: 390, size: .accessibility3)),
            ("jd_no_coupon_single", .init(width: 320, size: .accessibility3)),
            ("jd_no_coupon_single", Self.landscape(size: .accessibility3)),
        ]
        for (id, canvas) in cases {
            let name = "\(id)@\(Int(canvas.width))×\(Int(canvas.height))/200%"
            let page = try await open(id, canvas: canvas).0
            try assertBuyFillsBar(page, canvas: canvas, name: name)
            let buyLabel = try XCTUnwrap(page.probes["product.buy.label"], "缺 product.buy.label")
            assertTextWhole(buyLabel, name: name)
            XCTAssertGreaterThan(buyLabel.fontSize, buyLabel.baseFontSize, "\(name)：按钮字随系统放大")
            assertInside(buyLabel.rect, try page.probes.rect("product.buy"), "\(name)：按钮字在按钮内")

            // 大字号下入口会排到首屏以下：先滚到可视区，再量几何、再点
            try await scrollAskAIIntoView(page, name: name)
            try assertAskAIInCard(page, name: name)
            let askLabel = try XCTUnwrap(page.probes["product.askAI.label"], "缺 product.askAI.label")
            XCTAssertGreaterThan(askLabel.fontSize, askLabel.baseFontSize, "\(name)：【问问 AI】随系统放大")
            try assertAskAIOpensAgent(page, name: name)
        }
    }

    // MARK: - 加载骨架（§2.7）

    func testLoadingSkeletonFollowsRealLayoutWithoutAmounts() async throws {
        let page = try await openState(.hold).0
        let hero = try page.probes.rect("product.skeleton.hero")
        let card = try page.probes.rect("product.skeleton.card")
        assertNear(hero.width, 358, 0.5, "骨架头图块同宽")
        assertNear(hero.height, hero.width * ProductVisualLayoutTests.heroRatio, 1, "骨架头图块同比例")
        let inner = card.width - 32
        assertNear(try page.probes.rect("product.skeleton.price").width, inner * 0.4, 2, "价格行 40%")
        assertNear(try page.probes.rect("product.skeleton.title1").width, inner, 2, "标题第一行 100%")
        assertNear(try page.probes.rect("product.skeleton.title2").width, inner * 0.7, 2, "标题第二行 70%")
        for id in ["product.skeleton.price", "product.skeleton.rebate", "product.skeleton.title1",
                   "product.skeleton.title2"] {
            assertInside(try page.probes.rect(id), card, "\(id) 在骨架价格卡内")
        }
        assertInside(try page.probes.rect("product.skeleton.button"), try page.probes.rect("product.bottomBar"),
                     "骨架按钮块在底栏内")
        XCTAssertTrue(page.probes.records.values.filter { $0.role == "amount-part" }.isEmpty, "加载中不画金额占位字")
    }

    private func pairs(_ items: [CouliLayoutProbeRecord]) -> [(CouliLayoutProbeRecord, CouliLayoutProbeRecord)] {
        let sorted = items.sorted { $0.id < $1.id }
        var result: [(CouliLayoutProbeRecord, CouliLayoutProbeRecord)] = []
        for index in sorted.indices {
            for other in sorted.indices where other > index {
                result.append((sorted[index], sorted[other]))
            }
        }
        return result
    }
}

// MARK: - R4【问问 AI】与底栏判据

private extension ProductVisualAdaptTests {
    /// 横屏形状的矮窗口：高度不足以同屏放下头图、卡片和底栏。
    static func landscape(size: DynamicTypeSize = .large) -> ProductVisualHost.Canvas {
        .init(width: 844, height: 390, size: size, top: 0, bottom: 21)
    }

    /// 底栏外壳与主按钮：白底铺满到窗口底，内容限宽 600、四边留白，只有一行且由购买按钮占满，按钮在安全区之上。
    func assertBuyFillsBar(_ page: ProductVisualHost, canvas: ProductVisualHost.Canvas, name: String) throws {
        let bar = try page.probes.rect("product.bottomBar")
        let content = try page.probes.rect("product.bottomBar.content")
        let buy = try page.probes.rect("product.buy")
        let side = max(16, (canvas.width - 600) / 2)
        let bottom = max(canvas.bottom, 16)
        assertNear(bar.minX, 0, 0.5, "\(name)：底栏白底铺满整宽（左）")
        assertNear(bar.width, canvas.width, 0.5, "\(name)：底栏白底铺满整宽")
        assertNear(bar.maxY, canvas.height, 0.5, "\(name)：底栏白底到窗口底（含安全区）")
        assertNear(content.minX - bar.minX, side, 1, "\(name)：底栏左留白")
        assertNear(bar.maxX - content.maxX, side, 1, "\(name)：底栏右留白")
        assertNear(content.minY - bar.minY, 12, 1.5, "\(name)：底栏上内边距 12（含 1 分隔线）")
        assertNear(bar.maxY - content.maxY, bottom, 1, "\(name)：底栏下内边距 = max(安全区, 16)")

        XCTAssertGreaterThanOrEqual(buy.height, 48 - 0.5, "\(name)：主按钮最小高 48")
        assertNear(buy.minX, content.minX, 0.5, "\(name)：主按钮从左内边距起，左侧没有别的入口")
        assertNear(buy.maxX, content.maxX, 0.5, "\(name)：主按钮到右内边距")
        assertNear(buy.height, content.height, 1, "\(name)：底栏只有购买这一行")
        XCTAssertLessThanOrEqual(buy.maxY, canvas.height - bottom + 0.5, "\(name)：主按钮在安全区之上")
    }

    /// 入口在商品信息卡内、标题之后，图标与文字横排，命中区 ≥ 44，文字不截断；不进底栏。
    func assertAskAIInCard(_ page: ProductVisualHost, name: String) throws {
        let ask = try page.probes.rect("product.askAI")
        let icon = try page.probes.rect("product.askAI.icon")
        let label = try XCTUnwrap(page.probes["product.askAI.label"], "缺 product.askAI.label")
        let title = try page.probes.rect("product.title")
        assertInside(ask, try page.probes.rect("product.card"), "\(name)：【问问 AI】在商品信息卡内")
        XCTAssertGreaterThanOrEqual(ask.minY, title.maxY - 0.5, "\(name)：【问问 AI】在商品标题之后")
        assertDisjoint(ask, try page.probes.rect("product.bottomBar"), "\(name)：【问问 AI】不在底栏、不被底栏压住")
        XCTAssertGreaterThanOrEqual(ask.width, 44 - 0.01, "\(name)：【问问 AI】命中宽 ≥ 44")
        XCTAssertGreaterThanOrEqual(ask.height, 44 - 0.01, "\(name)：【问问 AI】命中高 ≥ 44")
        XCTAssertLessThanOrEqual(icon.maxX, label.rect.minX + 0.5, "\(name)：图标在左、文字在右（横排）")
        assertNear(icon.midY, label.rect.midY, 1.5, "\(name)：图标与文字同一行居中")
        assertInside(icon, ask, "\(name)：图标在命中区内")
        assertInside(label.rect, ask, "\(name)：文字在命中区内")
        assertTextWhole(label, name: name)
    }

    /// 可折行的字没有被截断：按自然宽度算出需要几行，实际高要放得下；一行放得下时不折行。
    func assertTextWhole(_ label: CouliLayoutProbeRecord, name: String) {
        // 自然宽度为 0 时下面的行数恒为 1，判据会空过
        XCTAssertGreaterThan(label.naturalWidth, 0, "\(name) \(label.id)：须上报自然宽度")
        let lineHeight = label.fontSize * 1.1
        let lines = max(1, Int(ceil(label.naturalWidth / max(label.rect.width, 1) - 0.01)))
        XCTAssertGreaterThanOrEqual(label.rect.height, CGFloat(lines) * lineHeight - 1,
                                    "\(name)「\(label.text)」被截断：需 \(lines) 行，实际高 \(label.rect.height)")
        if lines == 1 {
            XCTAssertLessThan(label.rect.height, lineHeight * 1.5, "\(name)「\(label.text)」放得下一行时不折行")
        }
    }

    /// 把入口滚进导航栏与底栏之间。入口随内容滚动、购买固定不动；两处的点按分别落在滚动内容里和滚动内容外。
    func scrollAskAIIntoView(_ page: ProductVisualHost, name: String) async throws {
        let window = try XCTUnwrap(page.window)
        let scroll = try XCTUnwrap(contentScroll(in: window), "\(name)：没有内容滚动容器")
        let bar = try page.probes.rect("product.bottomBar")
        let buy = try page.probes.rect("product.buy")
        var visible = scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: window)
        visible.size.height = min(visible.maxY, bar.minY) - visible.minY

        let before = try page.probes.rect("product.askAI")
        if !visible.contains(before) {
            let start = scroll.contentOffset.y
            let top = -scroll.adjustedContentInset.top
            let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            let target = min(max(start + before.midY - visible.midY, top), max(top, end))
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
            _ = await page.stableImage(expectImage: false)
            XCTAssertTrue(page.window === window, "\(name)：取样期间没有重挂页面")
            assertNear(before.minY - (try page.probes.rect("product.askAI").minY), target - start, 1.5,
                       "\(name)：【问问 AI】随内容滚动")
        }

        let ask = try page.probes.rect("product.askAI")
        assertInside(ask, visible, "\(name)：【问问 AI】能完整滚到导航栏与底栏之间")
        XCTAssertEqual(try page.probes.rect("product.buy"), buy, "\(name)：购买固定在底栏，不随内容滚动")
        let askHit = try XCTUnwrap(window.hitTest(CGPoint(x: ask.midX, y: ask.midY), with: nil), name)
        XCTAssertTrue(askHit.isDescendant(of: scroll), "\(name)：【问问 AI】中心的点按落在内容里：\(askHit)")
        let buyHit = try XCTUnwrap(window.hitTest(CGPoint(x: buy.midX, y: buy.midY), with: nil), name)
        XCTAssertFalse(buyHit.isDescendant(of: scroll), "\(name)：购买中心的点按落在底栏，不落在内容里：\(buyHit)")
    }

    /// 两个入口都可用；真正触发【问问 AI】后进入 AgentChat。放在每页最后：触发后已离开详情。
    func assertAskAIOpensAgent(_ page: ProductVisualHost, name: String) throws {
        try entry("product.buy", on: page)
        let ask = try entry("product.askAI", on: page)
        XCTAssertTrue(ask.label.contains("问问 AI"), "\(name)：读屏名 \(ask.label)")
        let router = page.fixture.routing.router
        XCTAssertNotEqual(router.lastDecision?.route, "AgentChat", "\(name)：前提，点之前没有去过 AgentChat")
        XCTAssertTrue(A11yTree.activate(ask), "\(name)：【问问 AI】能触发")
        XCTAssertEqual(router.lastDecision?.route, "AgentChat", name)
        XCTAssertEqual(router.tabRoot.route, "AgentChat", name)
    }

    /// 页面的纵向内容滚动容器：窗口里面积最大的一个（金额的框内横滑容器远小于它）。
    func contentScroll(in window: UIWindow) -> UIScrollView? {
        func scrolls(_ view: UIView) -> [UIScrollView] {
            ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls)
        }
        return scrolls(window).max {
            $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height
        }
    }
}

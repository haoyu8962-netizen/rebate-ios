@testable import Couli
import DesignSystem
import Foundation
import Orders
import SwiftUI
import UIKit
import XCTest

/// APP-08v-a 列表适配（brief §2.6、§4.5、§4.6；§9 风险 4、5、7）：200%（AX3）× 390 / 320 压力值、840 大屏统一 600 列、
/// 窄屏大字号筛选行与眼睛（APP-08 共性第 11 条）。裁切判据同时比尺寸与位置（APP-06v-a r2）。
@MainActor
final class OrderListVisualAdaptTests: OrderVisualTestCase {
    private func stressScript() throws -> OrderVisualStub.Script {
        var script = try listScript()
        script.pages["self"] = try .data(OrderVisualData.page("stress"))
        return script
    }

    /// 200% × 390 / 320：卡上唯一的金额（预估返 ¥99999.99）不缩不裁、整段在卡内；实付不在卡上；尾号整段在卡内；
    /// 标题最多两行（按同为 footnote 的状态字实际字号估：2 × 字号 × 1.6）；状态文字随字号放大、不出卡。
    func testFont200StressAmountTailAndStatus() async throws {
        for width: CGFloat in [390, 320] {
            let canvas = OrderVisualHost.Canvas(width: width, height: 1200, size: .accessibility3)
            let (_, image) = try await openList(stressScript(), canvas: canvas,
                                                waitFor: "order.card.STRESS.amount.right", images: [])
            let surface = ProductVisualPixels.RGB(CouliColor.backgroundSurface, dark: false)
            let card = try rect("order.card.STRESS")
            let content = try rect("orders.content")
            assertNear(card.minX, content.minX + 16, 1, "\(width)：卡片左边距 16")
            assertNear(card.maxX, content.maxX - 16, 1, "\(width)：卡片右边距 16（没被金额撑宽）")
            try assertWholeAmount("order.card.STRESS.amount.right", inside: card, "\(width)：预估返 ¥99999.99")
            // 诊断（不放宽下面的墨迹判据）：金额段放不下时 OrderAmountLine 退到 CouliDigitsScroller，横滑条只在真的溢出时出现，
            // 溢出时末端 16pt 渐隐会把尾数压淡到墨迹阈值以下——这时字形右端离测量框约「右侧留白 + 3pt」，正是墨迹判据要抓的情形。
            XCTAssertNil(host?.probes["order.card.STRESS.amount.right.scroller.scrollHint"],
                         "\(width)：金额段进了横滑并溢出（末端渐隐盖住尾数，不是整段可见）")
            try assertAmountInkFillsFrame("order.card.STRESS.amount.right", image: image, background: surface,
                                          "\(width)：预估返字形没被父级裁切")
            let right = try record("order.card.STRESS.amount.right")
            XCTAssertEqual(right.text, OrderVisualData.money(9_999_999))
            XCTAssertGreaterThan(right.fontSize, right.baseFontSize, "\(width)：金额随字号放大（真 200%）")
            XCTAssertNil(host?.probes["order.card.STRESS.amount.left"], "\(width)：实付不在卡上（只写一个金额）")
            let label = try record("order.card.STRESS.amount.right.label")
            // 标签与金额同一行，或标签整体在金额上一行（放不下时金额换到标签下，OrderAmountLine）；标签排到金额下面判失败。
            // 同一行（第①档，首行基线对齐）不能比 minY：金额按令牌行高（1.5 倍）占位、字居中，标签框是字体自身行高，
            // 两框顶边本来就差几 pt。所以比纵向中心：相差不到较矮一框的半高才算同一行。
            let sameLine = abs(label.rect.midY - right.rect.midY) <= min(label.rect.height, right.rect.height) / 2
            let labelAbove = label.rect.maxY <= right.rect.minY + 0.5
            XCTAssertTrue(sameLine || labelAbove,
                          "\(width)：标签 \(label.rect) 与金额 \(right.rect) 不在同一行、标签也不在金额上一行")
            let tail = try record("order.card.STRESS.number")
            assertInside(tail.rect, card, "\(width)：尾号整段在卡内")
            let status = try record("order.card.STRESS.status.label")
            XCTAssertGreaterThan(status.fontSize, status.baseFontSize, "\(width)：状态文字随字号放大")
            assertInside(status.rect, card, "\(width)：状态文字在卡内（换行不截断）")
            let title = try rect("order.card.STRESS.title")
            XCTAssertLessThanOrEqual(title.height, 2 * status.fontSize * 1.6, "\(width)：商品标题最多两行（lineLimit 2，省略）")
            assertInside(title, card, "\(width)：标题在卡内")
        }
    }

    /// 卡上的单号只剩「尾号 xxxx」（完整单号进详情，详情的换行 / 横滑 /【复制】排法见 OrderDetail 与 DigitsWrapOrderTests）：
    /// 320 × 200% 下尾号整段一行、不在中间断（实际宽 ≥ 自然宽、高 ≤ 1.5 行），卡上没有【复制】。
    func testFont200TailNumberStaysWholeOnOneLine() async throws {
        let canvas = OrderVisualHost.Canvas(width: 320, height: 1200, size: .accessibility3)
        try await openList(stressScript(), canvas: canvas, waitFor: "order.card.STRESS.number", images: [])
        let tail = try record("order.card.STRESS.number")
        XCTAssertTrue(tail.text.hasSuffix("3456"), "前提：压力卡尾号 3456（\(tail.text)）")
        XCTAssertGreaterThan(tail.fontSize, tail.baseFontSize, "前提：真 200%")
        let whole = DigitsRunJudge.width(tail.text, size: tail.fontSize, weight: .regular)
        XCTAssertGreaterThanOrEqual(tail.rect.width + 1, whole, "尾号整段（不拆行、不缩字）")
        XCTAssertLessThanOrEqual(tail.rect.height, DigitsRunJudge.lineHeight(tail.fontSize) * 1.5, "尾号单行")
        XCTAssertNil(host?.probes["order.card.STRESS.copy"], "卡上没有【复制】（在长按菜单）")
    }

    /// 320 × 200% 已选长筛选值（「拼多多」「2026 年 10 月」）：三个下拉整项换行（不挤一行）；三个下拉与标题行三个按钮命中区 ≥ 44、
    /// 两两不重叠，眼睛完整在内容列内（共性第 11 条）。
    func testFont200NarrowFiltersAndEyeKeepFullTargets() async throws {
        var script = try listScript()
        script.pages["self"] = try .data(OrderVisualData.page("month_options"))
        let canvas = OrderVisualHost.Canvas(width: 320, height: 1200, size: .accessibility3)
        let (page, _) = try await openList(script, canvas: canvas)
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        _ = controller.setPlatform("pdd")
        _ = await page.stable { _, _ in controller.snapshot.phase != .loading }
        _ = controller.setMonth("2026-10")
        _ = await page
            .stable { host, _ in
                host.probes["orders.filter.month.hit"] != nil && controller.snapshot.phase != .loading
            }
        let content = try rect("orders.content")
        let eye = try rect("orders.mask.hit")
        assertInside(eye, content, "眼睛命中区完整在内容列内")
        // 新稿：右上 搜索 / 眼睛 / 订单帮助 + 三个下拉（状态、平台、月份；放得下一行三等分，大字号窄屏放不下时整项换行）
        let targets = try [
            rect("orders.filter.status.hit"), rect("orders.filter.platform.hit"), rect("orders.filter.month.hit"),
            eye, rect("orders.searchToggle"), rect("orders.findEntry"),
        ]
        for id in ["status", "platform", "month"] {
            assertInside(try rect("orders.filter.\(id).label"), content, "\(id) 下拉完整在内容列内")
        }
        let filters = try ["status", "platform", "month"].map { try rect("orders.filter.\($0).label") }
        XCTAssertFalse(sameRow(filters[0], filters[1]) && sameRow(filters[1], filters[2]),
                       "320 × 200%：三等分放不下时整项换行，不再三个挤在一行（OrderFilterRowLayout）")
        for (index, lhs) in targets.enumerated() {
            XCTAssertGreaterThanOrEqual(lhs.height, 43.5, "目标 \(index) 命中 ≥ 44")
            XCTAssertGreaterThanOrEqual(lhs.width, 43.5, "目标 \(index) 命中宽 ≥ 44")
            for rhs in targets.dropFirst(index + 1) {
                assertDisjoint(lhs, rhs, "筛选 / 标题行按钮命中区不重叠")
            }
        }
    }

    /// 840 宽：头部、置顶行、提示条、卡片同一 600 列居中（APP-11v-a S2-4）。
    func testWideLayoutUsesOneCenteredColumnForHeaderPinnedAndCards() async throws {
        let canvas = OrderVisualHost.Canvas(width: 840, height: 2075)
        try await openList(listScript(self: "list_self_pinned"), canvas: canvas)
        let content = try rect("orders.content")
        assertNear(content.width, 600, 1, "内容限宽 600")
        assertNear(content.midX, 420, 1, "内容居中")
        for id in ["orders.titleRow", "orders.searchToggle", "orders.findPinned", "orders.tabs",
                   "orders.filter.status.label", "orders.filter.month.label", "order.card.A", "order.card.J"] {
            assertInside(try rect(id), content, "\(id) 在 600 列内")
        }
        assertNear(try rect("orders.findPinned").width, 568, 1, "置顶行与卡片同宽（600 − 2 × 16）")
        assertNear(try rect("order.card.A").width, 568, 1, "卡片宽 568")
        assertNear(try rect("orders.filter.month.label").maxX, content.maxX - 16, 1, "筛选行右缘 = 600 列右边距 16")

        let page = try fresh(listScript())
        try await page.prepareStale(canvas)
        _ = await page.stable { host, _ in host.probes["orders.stale"] != nil }
        assertInside(try rect("orders.stale"), try rect("orders.content"), "840 下提示条也在 600 列内")
    }

    /// 半屏是独立层：200% 时先断言半屏里的文字确实放大（APP-11v-b S2-4），再看选项完整、行高随字号增高。
    func testFont200SheetTextIsReallyScaled() async throws {
        let canvas = OrderVisualHost.Canvas(width: 390, height: 844, size: .accessibility3)
        let (page, _) = try await openList(listScript(), canvas: canvas)
        page.orders.listConfig?.sheet = .platform
        _ = await page.stable { host, _ in host.probes["orders.sheet.option.taobao.label"] != nil }
        let label = try record("orders.sheet.option.taobao.label")
        XCTAssertGreaterThan(label.fontSize, label.baseFontSize * 1.5, "半屏内字号确为大字号档")
        let row = try rect("orders.sheet.option.taobao")
        assertInside(label.rect, row, "选项文字完整在行内")
    }
}

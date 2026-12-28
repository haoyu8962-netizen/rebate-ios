@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import SwiftUI
import UIKit
import XCTest

/// APP-08v-a 订单列表的结构 / 几何 / 像素用例（brief §2.1–§2.3、§9；gaps G-O02 / G-O04 / G-O10 / G-O13）。
/// 真实 App 组装（OrderVisualHost）、visualOrders 同一份数据、固定时钟；测量经 §2 测量桥。断言先正后反（APP-06v-a S2-2）。
@MainActor
final class OrderListVisualLayoutTests: OrderVisualTestCase {
    private let tall = OrderVisualHost.Canvas(height: 1740)

    // MARK: - 标题行 / 置顶找回（G-O04）

    /// 不置顶：标题 22、标题行视觉高 44（命中区不撑高，Android a r1 S2-4）、右上「未跟单？去找回」命中 ≥ 44 且包住文字；没有置顶行。
    func testTitleRowIs44WithTopRightFindEntry() async throws {
        try await openList(listScript())
        try assertFont("orders.title", base: 22, "标题「订单」")
        let row = try rect("orders.titleRow")
        assertNear(row.height, 44, 1, "标题行视觉高（右上入口的 44 命中区不能撑高标题行）")
        let hit = try rect("orders.findEntry")
        let label = try rect("orders.findEntry.label")
        assertHit(hit, covers: label, "右上找回入口")
        XCTAssertTrue(sameRow(label, try rect("orders.title")), "找回入口与标题同一行")
        XCTAssertNil(host?.probes["orders.findPinned"], "claim_entry_pinned=false 时不画置顶行")
    }

    /// 置顶（list_self_pinned）：先验不置顶时右上入口在，再验置顶后——整行在分段与筛选下、首单上，与内容列同宽；文字 17、图标 20；
    /// 整行命中 ≥ 44；右上入口不再出现（两者互斥）。
    func testPinnedRowReplacesTopRightEntryBelowControls() async throws {
        try await openList(listScript())
        XCTAssertNotNil(host?.probes["orders.findEntry"], "前提：不置顶时右上入口存在")

        try await openPinnedViewport()
        XCTAssertNil(host?.probes["orders.findEntry"], "置顶时右上入口不显示（G-O04）")
        let pinned = try rect("orders.findPinned")
        let title = try rect("orders.titleRow")
        let tabs = try rect("orders.tabs")
        let content = try rect("orders.content")
        XCTAssertGreaterThanOrEqual(pinned.minY, title.maxY - 0.5, "置顶行在标题行之下")
        XCTAssertGreaterThanOrEqual(pinned.minY, tabs.maxY - 0.5, "置顶行不挤下分段")
        try assertPinnedBetweenFiltersAndFirstOrder(pinned)
        assertNear(pinned.minX, content.minX + 16, 1, "置顶行左缘 = 内容列左边距 16")
        assertNear(pinned.maxX, content.maxX - 16, 1, "置顶行右缘 = 内容列右边距 16")
        XCTAssertGreaterThanOrEqual(pinned.height, 43.5, "整行一个目标，高 ≥ 44")
        try assertFont("orders.findPinned.label", base: 17, "置顶行文字")
        let icon = try rect("orders.findPinned.icon")
        assertNear(icon.width, 20, 1, "找回图标 20")
        assertInside(icon, pinned, "图标在置顶行内")
    }

    /// 置顶只在自购：分享子 Tab 的响应即使带 claim_entry_pinned=true 也不置顶（测试内派生报文，不改共用文件）。
    func testPinnedOnlyAppliesToSelfScope() async throws {
        let share = try OrderVisualData.change(OrderVisualData.page("list_share"), ["claim_entry_pinned": true])
        var script = try listScript()
        script.pages["share"] = .data(share)
        try await openList(script, scope: "share", waitFor: "order.card.E", images: [])
        XCTAssertNotNil(host?.probes["order.card.E"], "前提：分享列表已显示")
        XCTAssertNil(host?.probes["orders.findPinned"], "scope=share 不置顶")
        XCTAssertNotNil(host?.probes["orders.findEntry"], "分享子 Tab 仍是右上入口")
    }

    /// 断网显示上次数据时按不置顶（置顶值与当时时间有关，缓存不存它）：先在线置顶，再断网缓存 → 右上入口回来、置顶行消失。
    func testStaleCacheIsNeverPinned() async throws {
        let page = try fresh(listScript(self: "list_self_pinned"))
        try await page.prepareStale(tall)
        _ = await page.stable { host, _ in host.probes["orders.stale"] != nil }
        XCTAssertNotNil(host?.probes["orders.stale"], "前提：已是断网缓存态")
        XCTAssertNotNil(host?.probes["order.card.A"], "缓存数据照常显示")
        XCTAssertNil(host?.probes["orders.findPinned"], "缓存态不置顶")
        XCTAssertNotNil(host?.probes["orders.findEntry"], "缓存态显示右上入口")
    }

    // MARK: - 断网提示条

    /// 提示条：标题下、子 Tab 上；断网图标（wifi.slash，不再是 info / 警告三角）20；警告浅底（暖色，不是次要底）；文字「…今天 09:30…」。
    func testStaleBannerHasWifiOffIconWarningBackgroundAndPosition() async throws {
        for dark in [false, true] {
            let page = try fresh(listScript())
            try await page.prepareStale(OrderVisualHost.Canvas(height: 1794, dark: dark))
            let shot = await page.stable { host, _ in host.probes["orders.stale"] != nil }
            let image = try XCTUnwrap(shot)
            let banner = try rect("orders.stale")
            XCTAssertGreaterThanOrEqual(banner.minY, try rect("orders.titleRow").maxY - 0.5, "提示条在标题下")
            XCTAssertLessThanOrEqual(banner.maxY, try rect("orders.tabs").minY + 0.5, "提示条在子 Tab 上")
            let iconRect = try rect("orders.stale.icon")
            assertNear(iconRect.width, 20, 1, "断网图标 20")
            let background = ProductVisualPixels(image).color(at: CGPoint(x: banner.maxX - 4, y: banner.midY))
            let muted = ProductVisualPixels.RGB(CouliColor.backgroundMuted, dark: dark)
            XCTAssertFalse(background.near(muted, tolerance: 4), "提示条底色是警告浅底，不是次要底（\(background)）")
            XCTAssertGreaterThan(background.red - background.blue, 12, "警告浅底是暖色（\(background)）")
            let nearest = await nearestIcon(
                image, in: iconRect,
                candidates: ["wifi.slash", "exclamationmark.triangle", "info.circle"],
                background: Color(uiColor: UIColor(red: CGFloat(background.red) / 255,
                                                   green: CGFloat(background.green) / 255,
                                                   blue: CGFloat(background.blue) / 255, alpha: 1)), dark: dark
            )
            XCTAssertEqual(nearest, "wifi.slash", "提示条图标应为断网图标（dark=\(dark)）")
            XCTAssertTrue(try record("orders.stale.text").text.contains("09:30"), "缓存时刻「今天 09:30」")
        }
    }

    // MARK: - 标题行按钮 / 子 Tab / 搜索 / 筛选（视觉与命中区分开，§9 风险 1）

    /// 第 4 批新稿：标题行右上 搜索、眼睛、订单帮助三个图标按钮（各 ≥ 44、不重叠、在标题行内）；子 Tab（系统分段）容器 = 命中区 44；
    /// 默认没有搜索框（点右上搜索才展开）；子 Tab 下隔 12（CouliSpacing.s3）是一行三个等宽下拉（状态、平台、月份）：
    /// 每个宽 = (内容列宽 − 2 × 16 − 2 × 8) / 3，视觉框即命中区（最小高 44），下箭头 16（icon.inline）在框内；所有命中区两两不重叠。
    func testHeaderControlsVisualHeightsAndHitTargetsDoNotOverlap() async throws {
        try await openList(listScript())
        let titleRow = try rect("orders.titleRow")
        var hits: [(String, CGRect)] = []
        for id in ["orders.searchToggle", "orders.mask.hit", "orders.findEntry"] {
            let hit = try rect(id)
            XCTAssertGreaterThanOrEqual(hit.width, 43.5, "\(id) 命中宽 ≥ 44")
            XCTAssertGreaterThanOrEqual(hit.height, 43.5, "\(id) 命中高 ≥ 44")
            assertInside(hit, titleRow, "\(id) 在标题行内（标题行视觉高 44，按钮不撑高）")
            hits.append((id, hit))
        }
        assertHit(try rect("orders.findEntry"), covers: try rect("orders.findEntry.label"), "右上订单帮助")
        // 子 Tab 已换系统分段（界面规则 ios.md §1「分段」）：每段不是独立视图、没有逐段探针，命中区按整组容器验（≥ 44、与其他命中区不重叠）。
        let tabsHit = try rect("orders.tabs")
        assertNear(tabsHit.height, 44, 1, "子 Tab（系统分段）容器 = 命中区 44")
        XCTAssertNil(host?.probes["orders.tab.self"], "系统分段不再挂逐段测量探针")
        hits.append(("tabs", tabsHit))
        XCTAssertNil(host?.probes["orders.searchBox"], "默认不显示搜索框（新稿：点右上搜索才展开）")
        let content = try rect("orders.content")
        let width = (content.width - 2 * 16 - 2 * 8) / 3
        let tabs = try rect("orders.tabs")
        var visuals: [CGRect] = []
        for filter in ["status", "platform", "month"] {
            let visual = try rect("orders.filter.\(filter).label")
            assertNear(visual.height, 44, 1, "筛选 \(filter) 视觉最小高 44（14 字 + 上下 4 不足 44 时取 44）")
            assertNear(visual.width, width, 1, "筛选 \(filter) 三等分：(内容列 \(content.width) − 32 − 16) / 3")
            let hit = try rect("orders.filter.\(filter).hit")
            assertHit(hit, covers: visual, "筛选 \(filter)")
            XCTAssertGreaterThanOrEqual(visual.minY, tabs.maxY + 12 - 0.5, "筛选 \(filter) 在子 Tab 下 12")
            hits.append((filter, hit))
            let chevron = try rect("orders.filter.\(filter).chevron")
            assertNear(chevron.width, 16, 1, "下箭头 16（icon.inline）")
            assertInside(chevron, visual, "下箭头在下拉框内")
            visuals.append(visual)
        }
        XCTAssertTrue(sameRow(visuals[0], visuals[1]) && sameRow(visuals[1], visuals[2]), "状态、平台、月份同一行")
        assertNear(visuals[0].minX, content.minX + 16, 1, "状态下拉左对齐内容左边距 16")
        assertNear(visuals[2].maxX, content.maxX - 16, 1, "月份下拉右对齐内容右边距 16")
        for (index, lhs) in hits.enumerated() {
            for rhs in hits.dropFirst(index + 1) {
                assertDisjoint(lhs.1, rhs.1, "命中区 \(lhs.0) 与 \(rhs.0) 不重叠")
            }
        }
    }

    /// 搜索框展开（有搜索词时一直展开，见 OrdersScreen.searchShown；点右上图标展开与收起后不弹键盘由 UITests 真点核）：
    /// 在子 Tab 下 12、筛选行上 12（CouliSpacing.s3），视觉高 44、与内容列同宽（内容列 − 2 × 16）；右上搜索图标转强调色不另测。
    func testSearchBoxShowsBetweenTabsAndFiltersWhenItHasText() async throws {
        let (page, _) = try await openList(listScript())
        XCTAssertNil(host?.probes["orders.searchBox"], "前提：默认收起")
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        controller.updateSearchText("纯牛奶")
        _ = await page.stable { host, _ in host.probes["orders.searchBox"] != nil }
        let box = try rect("orders.searchBox")
        let content = try rect("orders.content")
        assertNear(box.height, 44, 1, "搜索框视觉高 44")
        assertNear(box.width, content.width - 32, 1, "搜索框与内容列同宽（左右各 16）")
        XCTAssertGreaterThanOrEqual(box.minY, try rect("orders.tabs").maxY + 12 - 0.5, "搜索框在子 Tab 下 12")
        XCTAssertGreaterThanOrEqual(try rect("orders.filter.status.label").minY, box.maxY + 12 - 0.5, "筛选行在搜索框下 12")
    }

    /// 下拉按钮：默认值（全部）白底 background.surface；选了非默认值浅强调底 brand.subtle（新稿筛选行）。状态下拉用生产的分组入口选「预估中」。
    func testFilterChosenSubtleDefaultSurface() async throws {
        let (page, image) = try await openList(listScript())
        let subtle = ProductVisualPixels.RGB(CouliColor.brandSubtle, dark: false)
        let surface = ProductVisualPixels.RGB(CouliColor.backgroundSurface, dark: false)
        var status = try rect("orders.filter.status.label")
        XCTAssertTrue(ProductVisualPixels(image).color(at: CGPoint(x: status.minX + 6, y: status.midY))
            .near(surface, tolerance: 6), "默认「全部状态」白底")
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        _ = controller.setGroup("estimating")
        let shot = await page.stable { _, _ in controller.snapshot.phase != .loading }
        let pixels = try ProductVisualPixels(XCTUnwrap(shot))
        status = try rect("orders.filter.status.label")
        XCTAssertTrue(pixels.color(at: CGPoint(x: status.minX + 6, y: status.midY)).near(subtle, tolerance: 6),
                      "选了「预估中」：brand.subtle 底")
        let platform = try rect("orders.filter.platform.label")
        XCTAssertTrue(pixels.color(at: CGPoint(x: platform.minX + 6, y: platform.midY)).near(surface, tolerance: 6),
                      "未选的平台仍白底")
    }

    // MARK: - 半屏（O17、G-O13）

    /// 月份半屏：副标题「按付款时间」（G-O13）；选项行 ≥ 44、项间分隔线；选中项右侧圆圈对勾；earliest=2026-07 → 全部 + 10…7 月。
    func testMonthSheetSubtitleDividersAndCheckCircle() async throws {
        var script = try listScript()
        script.pages["self"] = try .data(OrderVisualData.page("month_options"))
        let (page, _) = try await openList(script, canvas: tall)
        page.orders.listConfig?.sheet = .month
        let shot = await page.stable { host, _ in host.probes["orders.sheet.option.all"] != nil }
        let image = try XCTUnwrap(shot)
        XCTAssertEqual(try record("orders.sheet.note").text, "按付款时间", "月份半屏副标题（G-O13）")
        let options = ["all", "2026-10", "2026-09", "2026-08", "2026-07"]
        var rows: [CGRect] = []
        for option in options {
            let row = try rect("orders.sheet.option.\(option)")
            XCTAssertGreaterThanOrEqual(row.height, 43.5, "选项 \(option) 行高 ≥ 44")
            rows.append(row)
        }
        XCTAssertNil(host?.probes["orders.sheet.option.2026-06"], "早于 earliest 的月份不出现")
        let check = try rect("orders.sheet.option.all.check")
        assertInside(check, rows[0], "选中项（全部）右侧对勾")
        XCTAssertNil(host?.probes["orders.sheet.option.2026-10.check"], "未选项没有对勾")
        let nearest = await nearestIcon(image, in: check, candidates: ["checkmark.circle", "checkmark"],
                                        background: CouliColor.backgroundSurface, dark: false)
        XCTAssertEqual(nearest, "checkmark.circle", "圆圈对勾，不是裸对勾")
        let pixels = ProductVisualPixels(image)
        let border = ProductVisualPixels.RGB(CouliColor.borderSubtle, dark: false)
        for index in 0..<(rows.count - 1) {
            let gap = CGRect(x: rows[index].midX - 20, y: rows[index].maxY - 1.5, width: 40,
                             height: max(3, rows[index + 1].minY - rows[index].maxY + 3))
            XCTAssertGreaterThan(count(pixels, in: gap, near: border, tolerance: 14), 0, "选项 \(index) 与下一项之间有分隔线")
        }
    }

    /// 平台半屏：淘宝 / 京东 / 拼多多前 20 官方图标（装饰），「全部平台」无图标；行 ≥ 44。
    func testPlatformSheetOptionsHave20PlatformIcons() async throws {
        let (page, _) = try await openList(listScript())
        page.orders.listConfig?.sheet = .platform
        _ = await page.stable { host, _ in host.probes["orders.sheet.option.taobao"] != nil }
        XCTAssertNil(host?.probes["orders.sheet.option.all.icon"], "全部平台没有图标")
        let window = try XCTUnwrap(page.window)
        let sheet = try XCTUnwrap(window.rootViewController?.presentedViewController?.view)
        for platform in OrderPlatformOptions.platforms {
            let row = try rect("orders.sheet.option.\(platform)")
            XCTAssertGreaterThanOrEqual(row.height, 43.5, "\(platform) 行高 ≥ 44")
            let icon = try rect("orders.sheet.option.\(platform).icon")
            // iOS 26 统一缩放浮动半屏，20 点图标按半屏坐标核对。行的命中区仍须在窗口内实测 ≥ 44。
            let local = sheet.convert(icon, from: window)
            assertNear(local.width, 20, 0.5, "\(platform) 图标 20")
            assertNear(local.height, 20, 0.5, "\(platform) 图标 20")
            assertInside(icon, row, "\(platform) 图标在行内")
        }
    }

    // MARK: - 骨架（O18）

    /// 加载骨架按新卡结构：首行两块（状态、右侧尾号）、64 图块 + 右列两行（在图右 12 = CouliSpacing.s3）、末行一个金额块（商品块下 12）；
    /// 旧结构的第三行、分隔线、第二个数字块、胶囊块不再有。
    func testSkeletonFollowsNewCardStructure() async throws {
        var script = try listScript()
        script.pages["self"] = .hold
        let page = try fresh(script)
        await page.showList()
        _ = await page.stable { host, _ in host.probes["orders.skeleton.0.image"] != nil }
        let prefix = "orders.skeleton.0."
        let card = try rect(prefix + "card")
        let badge = try rect(prefix + "badge")
        let time = try rect(prefix + "time")
        XCTAssertTrue(sameRow(badge, time), "首行两块同一行")
        assertNear(badge.minX, card.minX + 16, 1, "状态块左对齐")
        assertNear(time.maxX, card.maxX - 16, 1, "尾号块右对齐")
        let picture = try rect(prefix + "image")
        assertNear(picture.width, 64, 0.5, "图块 64")
        let lines = try (1...2).map { try rect(prefix + "line\($0)") }
        for line in lines {
            assertNear(line.minX, picture.maxX + 12, 1, "右列两行在图右 12")
        }
        let amount = try rect(prefix + "amount1")
        XCTAssertGreaterThanOrEqual(amount.minY, max(picture.maxY, lines[1].maxY) + 12 - 0.5, "金额块在商品块下 12")
        assertNear(amount.minX, card.minX + 16, 1, "金额块左对齐")
        for gone in ["line3", "divider", "amount2", "pill"] {
            XCTAssertNil(host?.probes[prefix + gone], "新骨架没有 \(gone)")
        }
    }
}

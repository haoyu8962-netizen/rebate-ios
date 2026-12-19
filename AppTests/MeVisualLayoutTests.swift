@testable import Couli
import DesignSystem
import Foundation
import MeCore
import SwiftUI
import UIKit
import XCTest

/// APP-12v「我的」结构 / 几何（brief §2，M1–M11、M13、M14 的 iOS 对应项；命中区 44pt，brief §4.3）。测量全部来自生产组件经 `couliProbe` 上报，
/// 文字取测量里的显示文字。字重量不出来，交快照基准与 compare（交回 §6）。容差：位置 ±1～1.5，块间距 ±3（字体度量差异）。
@MainActor
final class MeVisualLayoutTests: MeVisualTestCase {
    // MARK: - 页面骨架（M1）

    /// 左右 16、标题栏高 44、标题栏下 8、块间 12；标题 22 号左对齐。
    func testPageFrame() async throws {
        try await open()
        let bar = try rect("me.titleBar")
        assertNear(bar.height, 44, 1, "标题栏高 44")
        try assertBase("me.title", 22, "标题")
        assertNear(try rect("me.title").minX, 16, 1, "标题左对齐 16")
        let identity = try rect("me.identity")
        assertNear(identity.minY - bar.maxY, 8, 1, "标题栏下内容上边距 8（现状 12）")
        assertNear(identity.minX, 16, 1, "左边距 16")
        assertNear(identity.maxX, 374, 1, "右边距 16")
        let hero = try rect("me.hero")
        assertNear(hero.minY - identity.maxY, 12, 1, "身份卡 → 余额卡 12")
        var above = hero
        for group in ["orders_wallet", "promo", "more"] {
            let card = try rect("me.grid.\(group)")
            assertNear(card.minY - above.maxY, 12, 1, "\(group) 与上一块 12")
            assertNear(card.width, 358, 1, "\(group) 通栏")
            above = card
        }
    }

    /// 铃铛：视觉 24、命中 44 以图标为中心；不画未读红点（G-M09）。
    func testBellNoUnreadDot() async throws {
        let (_, image) = try await open()
        try assertHitCentered("me.bell.hit", covers: "me.bell.icon", visual: 24, "铃铛")
        let dot = try rect("me.bell.icon").insetBy(dx: -6, dy: -6)
        XCTAssertEqual(
            count(image, in: dot, near: pixel(CouliColor.brandPrimary, dark: false), tolerance: 30),
            0,
            "没有未读字段，不画红点"
        )
    }

    // MARK: - 通知引导条（M3、M4，G-M10）

    /// 中性底（background.muted，现状警告底）、次文字色铃铛 20、圆角 12、内边距 4/4/4/12；正文 14；关闭视觉 20、命中 44；两个目标不重叠。
    func testGuideBarNeutral() async throws {
        let (_, image) = try await open(Setup(hidden: true, guide: true), waitFor: "me.guideBar")
        let bar = try rect("me.guideBar")
        assertNear(bar.minX, 16, 1, "左边距 16")
        assertNear(bar.width, 358, 1, "通栏")
        assertNear(try rect("me.identity").minY - bar.maxY, 12, 1, "引导条 → 身份卡 12")
        try assertNear(bar.minY - rect("me.titleBar").maxY, 8, 1, "标题栏下 8")
        let icon = try rect("me.guideBar.icon")
        assertNear(icon.width, 20, 1, "铃铛 20")
        assertNear(icon.minX - bar.minX, 12, 1, "左内边距 12")
        try assertBase("me.guideBar.text", 14, "正文")
        try assertHitCentered("me.guideBar.close.hit", covers: "me.guideBar.close", visual: 20, "关闭")
        let close = try rect("me.guideBar.close.hit")
        assertNear(bar.maxX - close.maxX, 4, 1.5, "右内边距 4")
        XCTAssertGreaterThanOrEqual(close.minY - bar.minY, 3, "上内边距 ≥ 4")
        XCTAssertGreaterThanOrEqual(bar.maxY - close.maxY, 3, "下内边距 ≥ 4")
        let body = try rect("me.guideBar.open.hit")
        XCTAssertGreaterThanOrEqual(body.height, 43.5, "正文命中 ≥ 44")
        assertDisjoint(body, close, "正文 / 关闭 命中区")
        let edge = CGRect(x: bar.minX + 2, y: bar.midY - 8, width: 6, height: 16)
        XCTAssertGreaterThan(
            share(image, in: edge, near: pixel(CouliColor.backgroundMuted, dark: false), tolerance: 2),
            0.8,
            "底色是 background.muted"
        )
        XCTAssertLessThan(count(image, in: icon, near: pixel(CouliColor.statusWarningText, dark: false)), 5, "铃铛不再是警告色")
        XCTAssertGreaterThan(count(image, in: icon, near: pixel(CouliColor.textSecondary, dark: false)), 5, "铃铛次文字色")
    }

    /// 「去开启」链接样式：测量给出尾段文字，整句文字不变；链接色墨迹落在尾段框内。
    func testGuideBarLinkTail() async throws {
        let (host, image) = try await open(Setup(hidden: true, guide: true), waitFor: "me.guideBar.cta")
        XCTAssertEqual(try text("me.guideBar.text"), host.texts.text("perm.push.guide_bar"), "整句")
        XCTAssertEqual(try text("me.guideBar.cta"), "去开启", "最后一个句号之后的尾段")
        let cta = try rect("me.guideBar.cta")
        assertInside(cta, try rect("me.guideBar.text"), "尾段在正文框内")
        XCTAssertGreaterThan(count(image, in: cta, near: pixel(CouliColor.textLink, dark: false)), 20, "链接色")
    }

    /// G-M10 切分（走生产页面，测试不实现切分）：尾 1 / 8 字切；无句号、句尾空、尾 9 字回退整句普通样式（先正后反）。
    func testGuideBarSplitCases() async throws {
        let cases: [(String, String?)] = [
            ("通知没有开启。去", "去"),
            ("通知没有开启。一二三四五六七八", "一二三四五六七八"),
            ("第一句。第二句。去开启", "去开启"),
            ("通知没有开启去开启", nil),
            ("通知没有开启。", nil),
            ("通知没有开启。一二三四五六七八九", nil),
        ]
        for (sentence, tail) in cases {
            let setup = Setup(hidden: true, guide: true, custom: true,
                              overrides: ["perm.push.guide_bar": sentence])
            try await open(setup, waitFor: "me.guideBar.text")
            XCTAssertEqual(try text("me.guideBar.text"), sentence, "整句不丢字")
            if let tail {
                XCTAssertEqual(try text("me.guideBar.cta"), tail, sentence)
            } else {
                XCTAssertFalse(has("me.guideBar.cta"), "\(sentence)：回退整句普通样式")
            }
        }
    }

    /// 切分结论不残留（APP-08v-a r1 S2-1）：同一页面文案换成不可切后，上一份的链接样式清除。
    func testGuideBarSplitNotStale() async throws {
        let setup = Setup(hidden: true, guide: true, custom: true,
                          overrides: ["perm.push.guide_bar": "通知没有开启。去开启"])
        let (host, _) = try await open(setup, waitFor: "me.guideBar.cta")
        host.custom?.texts?.set("perm.push.guide_bar", "通知没有开启")
        host.fixture.me.mask.set(false)
        _ = try await frame { !$0.probes.records.keys.contains("me.guideBar.cta") }
        XCTAssertEqual(try text("me.guideBar.text"), "通知没有开启")
    }

    // MARK: - 身份卡（M5–M8）

    /// UI-r3 身份行（personal.css .idRow4）：不再是白卡，直接放在页面渐变底上；头像 56（s12 48 + s2 8）、品牌标 40（me-mark 图）；
    /// 行无左内边距（与页面内容左缘 16 对齐）、上下各 s1 4 → 行高 56 + 4 × 2 = 64；横向 s3 12；昵称 title 22（tokens.font.size.title）；纵向 s1 4。
    func testIdentityCardGeometry() async throws {
        try await open(waitFor: "me.avatar")
        let card = try rect("me.identity")
        let avatar = try rect("me.avatar")
        assertNear(avatar.width, 56, 0.5, "头像宽")
        assertNear(avatar.height, 56, 0.5, "头像高")
        assertNear(try rect("me.avatar.icon").width, 40, 1, "品牌标 40（MeAvatar 固定 40）")
        assertNear(avatar.minX - card.minX, 0, 1, "身份行无左内边距：头像贴内容左缘")
        assertNear(card.minX, 16, 1, "内容左缘 16")
        assertNear(card.height, 56 + 4 * 2, 3, "行高 = 头像 56 + 上下 s1 4")
        let name = try rect("me.nickname")
        assertNear(name.minX - avatar.maxX, 12, 1, "横向 12")
        try assertBase("me.nickname", 22, "昵称（title 22）")
        XCTAssertEqual(try text("me.nickname"), "凑狸用户")
        assertNear(try rect("me.invite.row").minY - name.maxY, 4, 1.5, "右栏纵向 4")
    }

    /// UI-r3 .idTitle4 / .idCopy4：邀请关系做成小标签跟在昵称同排（流式间距 s2 8 + 标签左右内边距 s2 8 → 字距昵称 16）；
    /// 下一行是「我的邀请码」+ 码 + 复制（12 号，行高 18，复制命中 44 不撑高）。复制命中区不盖邀请人（旧断言「项间 12」的意图）。
    func testInviteRowFlow() async throws {
        let (_, image) = try await open(waitFor: "me.invite.row")
        let row = try rect("me.invite.row")
        assertNear(row.height, 18, 1.5, "行高 18（命中区不撑高）")
        try assertBase("me.invite.label", 12, "「我的邀请码」")
        try assertBase("me.invite.code", 12, "码")
        try assertBase("me.invite.inviter", 12, "邀请人")
        XCTAssertEqual(try text("me.invite.code"), "K7M3QX")
        XCTAssertEqual(try text("me.invite.inviter"), "邀请人：已绑定")
        try assertSameLine("me.nickname", "me.invite.inviter", "邀请关系与昵称同排")
        let inviter = try rect("me.invite.inviter")
        try assertNear(inviter.minX - rect("me.nickname").maxX, 16, 1.5, "昵称 → 邀请人字 = 流式 8 + 标签内边距 8")
        XCTAssertLessThanOrEqual(inviter.maxY, row.minY + 0.5, "邀请码行在昵称行之下")
        try assertSameLine("me.invite.code", "me.invite.copy", "复制同一行")
        let code = try rect("me.invite.code")
        let copy = try rect("me.invite.copy")
        XCTAssertGreaterThanOrEqual(copy.minX, code.maxX - 0.5, "复制在码之后")
        XCTAssertLessThanOrEqual(copy.minX - code.maxX, 10, "复制紧随码末字")
        try assertHitCentered("me.invite.copy.hit", covers: "me.invite.copy", visual: 16, "复制")
        // 旧断言「命中区与邀请人不相交」是邀请人与复制同一行时的写法。新稿邀请人是上一行昵称旁的不可点标签，邀请码行与它只隔 s1 4；
        // 16 的图标配 44 命中区、以图标为中心，上沿必然伸进标签下沿（稿里复制按钮本身也用负外边距把命中区伸进上下行）。
        // 换成三条：图标本身不碰标签、命中区压入不过文字中线、不盖别的可点控件——邀请码行上移贴到标签上、或命中区抢别的点击时仍会失败。
        let hit = try rect("me.invite.copy.hit")
        let tag = inviter.insetBy(dx: -CouliSpacing.s2, dy: -CouliSpacing.s1)
        assertDisjoint(copy, tag, "复制图标不压邀请人标签（标签 = 文字外扩内边距 8 / 4）")
        XCTAssertGreaterThanOrEqual(
            hit.minY, inviter.midY,
            "复制命中区最多压到邀请人文字下半（点标签上半不会误触复制）：命中区上沿 \(hit.minY)，文字中线 \(inviter.midY)"
        )
        let records = page.map { Array($0.probes.records.values) } ?? []
        for other in records where other.role == "hit" && other.id != "me.invite.copy.hit" {
            assertDisjoint(hit, other.rect, "复制命中区不盖 \(other.id)")
        }
        XCTAssertGreaterThan(count(image, in: copy, near: pixel(CouliColor.textLink, dark: false)), 5, "复制图标链接色")
    }

    /// G-M08 / G05 + 契约 getMe.invite_blocked_reason（BR-INV-18 / 19）：invite_code=null 时整段邀请码不显示、不显示原因；邀请人仍在。
    /// unavailable（其他暂不可邀请）→「推广与邀请」组照常、邀请页里说「暂不可邀请」；self_minor（已识别未满 18）→ 整组隐藏。
    /// 共用向量 me_no_invite_code 没有这个字段（不改共用文件），这里在报文副本上补。
    func testNoInviteCodeHidesOnlyTheCode() async throws {
        for reason in ["unavailable", "self_minor"] {
            var me = try MeVisualData.profile("me_no_invite_code")
            me["invite_blocked_reason"] = reason
            let body = try WalletVisualData.json(me)
            let setup = Setup(profile: "me_no_invite_code", reply: .envelope(code: 0, data: body, headers: [:]))
            let (host, _) = try await open(setup, waitFor: "me.invite.inviter")
            for id in ["me.invite.label", "me.invite.code", "me.invite.copy", "me.invite.copy.hit"] {
                XCTAssertFalse(has(id), "\(reason)：\(id) 不显示")
            }
            let grid = host.controller.view(host.repo.state, masked: false).grid
            if reason == "unavailable" {
                XCTAssertTrue(grid.contains { $0.item == "邀请好友" }, "unavailable：邀请好友照常（BR-INV-18）")
                XCTAssertTrue(has("me.grid.promo"), "unavailable：推广与邀请组照常（G-M08）")
            } else {
                XCTAssertFalse(grid.contains { $0.group == MeView.groupPromo }, "self_minor：整组隐藏（BR-INV-19）")
                XCTAssertFalse(has("me.grid.promo"), "self_minor：推广与邀请组不显示")
            }
        }
    }

    /// 可补填数据下身份卡「未绑定」、码 R8T4WN、¥0；补填条不显示（G-M06）。
    func testBackfillEligibleStillNoStrip() async throws {
        try await open(Setup(profile: "me_new_user"), waitFor: "me.invite.inviter")
        XCTAssertEqual(try text("me.invite.inviter"), "邀请人：未绑定")
        XCTAssertEqual(try text("me.invite.code"), "R8T4WN")
        XCTAssertFalse(allTexts.contains { $0.contains("补填") || $0.contains("去填写") }, "G-M06 不显示补填条")
    }

    // MARK: - 余额卡（M9–M11）

    /// 内边距 20、首行紧凑（不被眼睛 44 命中撑高）、眼睛 20 间距 4、行距 12。UI-r3 首行右侧多了「钱包 ›」（D-21）：命中 44、上下各收 s2 8，
    /// 首行视觉高上限 = 44 − 8 × 2 = 28。
    func testHeroHeaderCompact() async throws {
        try await open(waitFor: "me.hero.titleRow")
        let hero = try rect("me.hero")
        let row = try rect("me.hero.titleRow")
        XCTAssertLessThanOrEqual(row.height, 28.5, "首行视觉高 ≤ 28（钱包入口 44 − 上下 8）")
        assertNear(row.minY - hero.minY, 20, 1.5, "上内边距 20")
        let title = try rect("me.hero.title")
        assertNear(title.minX - hero.minX, 20, 1, "左内边距 20")
        try assertBase("me.hero.title", 14, "可提现余额")
        XCTAssertEqual(try text("me.hero.title"), "可提现余额")
        try assertHitCentered("me.hero.eye.hit", covers: "me.hero.eye", visual: 20, "眼睛")
        assertNear(try rect("me.hero.eye").minX - title.maxX, 4, 1.5, "眼睛紧贴标题 4")
    }

    /// 大数 34、【提现】最小宽 96 视觉高 48、同行；与首行 12、与预估块 12。
    func testHeroAmountRow() async throws {
        try await open(waitFor: "me.hero.withdraw")
        try assertBase("me.hero.amount", 34, "大数")
        let amount = try rect("me.hero.amount")
        let button = try rect("me.hero.withdraw")
        XCTAssertGreaterThanOrEqual(button.width, 95.5, "最小宽 96")
        assertNear(button.height, 48, 1, "视觉高 48")
        XCTAssertTrue(sameRow(amount, button), "同行")
        assertNear(try rect("me.hero").maxX - button.maxX, 20, 1, "右内边距 20")
        let rowTop = min(amount.minY, button.minY)
        let rowBottom = max(amount.maxY, button.maxY)
        try assertNear(rowTop - rect("me.hero.titleRow").maxY, 12, 3, "首行 → 第二行 12")
        assertNear(try rect("me.estimate").minY - rowBottom, 12, 3, "第二行 → 预估块 12")
    }

    /// M11：钟表 14 + 标签 14、数值 22；UI-r3 标签与数值同排（流式横距 s2 8），数值不再落到下一行；到卡底 20；不出现无字段的两行（G-M02）。
    func testEstimateBlock() async throws {
        try await open(waitFor: "me.estimate")
        assertNear(try rect("me.estimate.clock").width, 14, 1, "钟表 14（现状 16）")
        try assertBase("me.estimate.label", 14, "预估收益")
        try assertBase("me.estimate.value", 22, "数值")
        XCTAssertEqual(try text("me.estimate.label"), "预估收益")
        try assertSameLine("me.estimate.label", "me.estimate.value", "标签与数值同排")
        try assertNear(try rect("me.estimate.value").minX - rect("me.estimate.label").maxX, 8, 1.5, "横距 s2 8")
        try assertNear(try rect("me.hero").maxY - rect("me.estimate").maxY, 20, 1.5, "下内边距 20")
        XCTAssertFalse(allTexts.contains { $0.contains("其中已收货") || $0.contains("最早预计") }, "G-M02 不显示")
    }

    /// 金额隐藏：眼睛换带斜线（判据只比「离谁近」）；显示态是睁眼。
    func testHiddenEyeIcon() async throws {
        let solid = CouliColor.token("rebate.solid.background")
        let white = CouliColor.token("rebate.solid.text")
        let candidates = ["eye", "eye.slash"]
        let (_, shown) = try await open(waitFor: "me.hero.eye")
        let opened = await nearestIcon(shown, in: try rect("me.hero.eye"), candidates: candidates, background: solid,
                                       ink: white)
        XCTAssertEqual(opened, "eye")
        let (_, hidden) = try await open(Setup(hidden: true), waitFor: "me.hero.eye")
        let closed = await nearestIcon(hidden, in: try rect("me.hero.eye"), candidates: candidates, background: solid,
                                       ink: white)
        XCTAssertEqual(closed, "eye.slash")
    }
}

extension MeVisualLayoutTests {
    // MARK: - 宫格（M14）

    /// 每组一张白卡：左右下 8、上 16、标题缩进 8、标题 17、格高 ≥ 72、图标 24；列数 = 本组格数（最多 4，EntryGrid columns: min(4, n)），
    /// 格宽 = (358 − 左右 8 × 2) / 列数。分组与顺序照 UI-r3 personal.js personPage4：「订单与钱包」= 我的订单、提现记录、余额流水，3 格 3 列
    /// （rebateGroup，--slots:3；「钱包」改为余额卡「钱包 ›」）；「设置」改到标题栏齿轮（UI-r3 memberHeading4）。负责人 2026-12-18 定：不再提供
    /// 「找回订单」入口（取代 12-04 D-21 的四格），订单帮助在「订单」页右上，不在宫格。
    func testGridGeometryAndOrder() async throws {
        try await open(waitFor: "me.grid.more")
        let groups: [(String, [String])] = [
            ("orders_wallet", ["我的订单", "提现记录", "余额流水"]),
            ("promo", ["邀请好友"]),
            ("more", ["帮助中心", "联系客服", "授权管理"]),
        ]
        for (group, items) in groups {
            let card = try rect("me.grid.\(group)")
            let title = try rect("me.grid.\(group).title")
            try assertBase("me.grid.\(group).title", 17, "\(group) 标题")
            assertNear(title.minY - card.minY, 16, 2, "\(group) 上 16")
            assertNear(title.minX - card.minX, 16, 1, "\(group) 标题 = 卡内 8 + 缩进 8")
            let columns = CGFloat(min(4, items.count))
            var left = card.minX + 8
            for item in items {
                let cell = try rect("me.cell.\(item)")
                assertNear(cell.minX, left, 1, "\(item) 顺次排列、卡内左 8")
                assertNear(cell.width, (358 - 16) / columns, 1, "\(item) \(Int(columns)) 列")
                XCTAssertGreaterThanOrEqual(cell.height, 71.5, "\(item) 格高 ≥ 72")
                assertInside(try rect("me.cell.\(item).icon"), cell, "\(item) 图标在格内")
                assertNear(try rect("me.cell.\(item).icon").width, 24, 1, "\(item) 图标 24")
                left = cell.maxX
            }
            try assertNear(card.maxY - rect("me.cell.\(items[0])").maxY, 8, 1.5, "\(group) 下 8")
        }
        for gone in ["我的收藏", "分享赚", "收益看板", "补填邀请码"] {
            XCTAssertFalse(has("me.cell.\(gone)"), "\(gone) 不显示（since.ios 为 null / 本端无页面）")
        }
        XCTAssertFalse(has("me.cell.找回订单"), "找回订单不显示（负责人 2026-12-18）")
    }

    /// 公开版：收益看板紧跟邀请好友、图标是 UI-r3 的 trend（personal.js promoters 'trend'；原 G-M17 柱状图已被新稿替换）；开关或路由任一不满足都不显示。
    func testEarningsCellBarChart() async throws {
        let routes = try MeVisualData.routes("routes_public")
        let (_, image) = try await open(Setup(custom: true, routes: routes, earnings: true),
                                        waitFor: "me.cell.收益看板.icon")
        assertNear(try rect("me.cell.收益看板").minX, try rect("me.cell.邀请好友").maxX, 1, "缺格顺次前移")
        let nearest = await nearestIcon(image, in: try rect("me.cell.收益看板.icon"),
                                        candidates: ["chart.bar", "chart.line.uptrend.xyaxis"],
                                        background: CouliColor.backgroundSurface, ink: CouliColor.textPrimary)
        XCTAssertEqual(nearest, "chart.line.uptrend.xyaxis", "收益看板 = 趋势图（UI-r3）")
        let beta = try MeVisualData.routes("routes_beta")
        for (name, available, flag) in [("开关关", routes, false), ("路由缺", beta, true)] {
            try await open(Setup(custom: true, routes: available, earnings: flag), waitFor: "me.cell.邀请好友")
            XCTAssertFalse(has("me.cell.收益看板"), name)
        }
    }

    // MARK: - 游客（M13）

    /// 内边距 16、行与按钮 16、标题 17、说明 14、通栏【登录 / 注册】视觉 48；无铃铛、余额卡、引导条；「更多服务」只剩帮助中心一格，
    /// 「设置」在标题栏齿轮（UI-r3），执行器的游客宫格仍给 Settings。
    func testGuestCard() async throws {
        let setup = Setup(profile: nil, canvas: .init(height: 844), guest: true, phase: nil)
        let (host, _) = try await open(setup, waitFor: "me.guest.login")
        let card = try rect("me.guest")
        let avatar = try rect("me.avatar")
        assertNear(card.minX, 16, 1, "左边距 16")
        assertNear(avatar.minX - card.minX, 16, 1, "内边距 16")
        assertNear(avatar.minY - card.minY, 16, 1, "内边距 16")
        assertNear(avatar.width, 56, 0.5, "头像 56")
        try assertBase("me.guest.title", 17, "标题")
        try assertBase("me.guest.desc", 14, "说明")
        let login = try rect("me.guest.login")
        assertNear(login.height, 48, 1, "按钮视觉 48")
        assertNear(login.minX - card.minX, 16, 1, "按钮通栏")
        assertNear(card.maxX - login.maxX, 16, 1, "按钮通栏")
        assertNear(login.minY - avatar.maxY, 16, 1.5, "行与按钮 16")
        assertNear(card.maxY - login.maxY, 16, 1, "下内边距 16")
        assertNear(try rect("me.titleBar").height, 44, 1, "标题栏高 44")
        try assertNear(card.minY - rect("me.titleBar").maxY, 8, 1, "标题栏下 8")
        for id in ["me.bell.icon", "me.hero", "me.guideBar", "me.identity", "me.grid.orders_wallet", "me.grid.promo"] {
            XCTAssertFalse(has(id), "游客没有 \(id)")
        }
        assertNear(try rect("me.grid.more").minY - card.maxY, 12, 1, "更多服务在下方 12")
        XCTAssertTrue(has("me.cell.帮助中心"))
        XCTAssertFalse(has("me.cell.设置"), "设置不在宫格（在标题栏）")
        XCTAssertTrue(host.controller.view(host.repo.state, masked: false).grid.contains { $0.route == "Settings" },
                      "标题栏齿轮的来源：游客宫格仍有 Settings")
        XCTAssertFalse(has("me.cell.联系客服"))
        XCTAssertEqual(host.repo.state.phase, .idle, "游客不读 getMe")
    }
}

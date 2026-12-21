@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import SwiftUI
import UIKit
import XCTest

extension OrderVisualTestCase {
    /// 打开一份详情（details / reasonDetails 原样，或测试内派生），等状态卡与（有图时）商品图稳定。
    @discardableResult
    func openDetail(_ detail: [String: Any], canvas: OrderVisualHost.Canvas = .init(), hidden: Bool = false,
                    file: StaticString = #filePath, line: UInt = #line) async throws -> (OrderVisualHost, UIImage) {
        let id = try XCTUnwrap(detail["order_id"] as? String, file: file, line: line)
        let page = try fresh(OrderVisualStub.Script(details: [id: .data(detail)]))
        page.setHidden(hidden)
        try await page.showDetail(id, canvas)
        let expectImage = detail["image_url"] is String
        let image = await page.stable(file: file, line: line) { host, image in
            guard host.probes["orderDetail.statusCard"] != nil else { return false }
            return !expectImage || host.thumbnailDrawn(image, id: id)
        }
        return try (page, XCTUnwrap(image, "详情没有截到稳定画面", file: file, line: line))
    }

    @discardableResult
    func openDetail(_ name: String, canvas: OrderVisualHost.Canvas = .init(), hidden: Bool = false,
                    file: StaticString = #filePath, line: UInt = #line) async throws -> (OrderVisualHost, UIImage) {
        try await openDetail(OrderVisualData.detail(name), canvas: canvas, hidden: hidden, file: file, line: line)
    }
}

/// APP-08v-b 订单详情的结构 / 几何 / 像素用例（brief §2.4–§2.5；gaps G-O03 / G-O06 / G-O07 / G-O08 / G-O09；
/// Android b 评审 r1 S2-1…S2-4）。资金页口径：金额 null 不补 0、不由别的字段推算、隐藏覆盖新位置、未知状态不显示金额与写动作。
@MainActor
final class OrderDetailVisualLayoutTests: OrderVisualTestCase {
    // MARK: - 状态卡首行（第 4 批新稿）

    /// 首行：小字「订单状态」12（caption）→ 状态标题 17（body / 600）在其下；新稿不再画状态图标（原 `orderDetail.status.icon` 拿掉）。
    /// 已结算的成功色从标题挪到大金额（`OrderPrimaryAmount.color`：返利类格有正数金额时取 `OrderTone`，CREDITED = 成功色）。
    func testStatusCaptionAboveTitleAndSettledAmountInSuccessTone() async throws {
        let cases = [
            "detail_estimated", "detail_settled", "detail_part_clawed", "detail_no_rebate", "detail_unknown",
            "detail_clawed_back", "detail_price_compare_no_rebate", "detail_presale",
        ]
        for name in cases {
            let (_, image) = try await openDetail(name)
            try assertFont("orderDetail.status.title", base: 17, "\(name) 状态标题")
            let caption = try record("orderDetail.status.caption")
            XCTAssertEqual(caption.text, "订单状态", "\(name) 首行小字（草稿键 order_detail.status_caption）")
            assertNear(caption.baseFontSize, 12, 0.5, "\(name) 首行小字 caption 12")
            let title = try rect("orderDetail.status.title")
            // 首行与标题在同一个 VStack(spacing: s1 = 4) 里：小字在上
            XCTAssertLessThanOrEqual(caption.rect.maxY, title.minY + 0.5, "\(name) 小字在状态标题之上")
            assertNear(caption.rect.minX, title.minX, 1, "\(name) 小字与标题左对齐")
            XCTAssertNil(host?.probes["orderDetail.status.icon"], "\(name) 新稿没有状态图标")
            if name == "detail_settled" {
                let amount = try rect("orderDetail.amount.rebate")
                let tone = ProductVisualPixels.RGB(CouliColor.statusSuccessText, dark: false)
                XCTAssertGreaterThan(count(ProductVisualPixels(image), in: amount, near: tone, tolerance: 30), 20,
                                     "\(name) 已结算大金额为成功色")
            }
        }
    }

    // MARK: - 金额（第 4 批新稿：一个大金额 + 实付小字；资金红线）

    /// 有返利类格时：只写一个大金额（返利 28 / 700）在上，下一行实付小字（14，次文字）；两行标签左对齐、都在状态卡内。
    func testDetailOneBigRebateThenPaidSmallLine() async throws {
        try await openDetail("detail_estimated")
        let rebate = try record("orderDetail.amount.rebate")
        let paid = try record("orderDetail.amount.paid")
        XCTAssertEqual(rebate.text, OrderVisualData.money(450), "WAITING 预估返")
        XCTAssertEqual(paid.text, OrderVisualData.money(3990), "实付")
        XCTAssertLessThanOrEqual(rebate.rect.maxY, paid.rect.minY + 0.5, "大金额在上、实付小字在下一行")
        assertNear(try rect("orderDetail.amount.rebate.label").minX, try rect("orderDetail.amount.paid.label").minX, 1,
                   "两行左对齐（同一 VStack leading）")
        assertNear(rebate.baseFontSize, 28, 0.5, "返利大金额 28（heading）")
        assertNear(paid.baseFontSize, 14, 0.5, "实付小字 14（footnote）")
        let card = try rect("orderDetail.statusCard")
        assertInside(rebate.rect, card, "大金额在状态卡内")
        assertInside(paid.rect, card, "实付小字在状态卡内")
    }

    /// 大金额只来自返利类格或已付定金：NO_REBATE、未知状态不写大金额，但实付小字（14）仍在；已付定金照常写成大金额（28）。
    func testNoRebateAndUnknownKeepOnlyPaidSmallLineDepositIsBig() async throws {
        for name in ["detail_price_compare_no_rebate", "detail_unknown"] {
            try await openDetail(name)
            XCTAssertNil(host?.probes["orderDetail.amount.rebate"], "\(name) 不写返利大金额")
            let paid = try record("orderDetail.amount.paid")
            XCTAssertFalse(paid.text.isEmpty, "\(name) 实付小字仍在")
            assertNear(paid.baseFontSize, 14, 0.5, "\(name) 实付是小字 14，不升成大金额")
        }
        try await openDetail("detail_presale")
        let deposit = try record("orderDetail.amount.paid")
        XCTAssertEqual(deposit.text, OrderVisualData.money(3000), "已付定金照常写")
        assertNear(deposit.baseFontSize, 28, 0.5, "已付定金是大金额 28")
    }

    /// 已结算实返取 actual、扣回「-¥8」墨棕（不染返利色）、INVALID 返利 ¥0 墨棕；预售只一格「已付定金」；NO_REBATE 只实付；
    /// 未知状态只实付（est / actual / clawback 哨兵都不显示）；null 不补 0。
    func testDetailMoneyComesOnlyFromItsOwnFields() async throws {
        var (_, image) = try await openDetail("detail_settled")
        XCTAssertEqual(try record("orderDetail.amount.rebate").text, OrderVisualData.money(320), "已结算显示实返 actual_fen")

        (_, image) = try await openDetail("detail_clawed_back")
        let claw = try record("orderDetail.amount.rebate")
        XCTAssertEqual(claw.text, CouliFormat.moneySigned(fen: -800), "扣回「-¥8」")
        let rebateTone = ProductVisualPixels.RGB(CouliColor.rebateText, dark: false)
        XCTAssertEqual(count(ProductVisualPixels(image), in: claw.rect, near: rebateTone, tolerance: 24), 0,
                       "扣回金额墨棕，不用返利强调色")

        (_, image) = try await openDetail("detail_no_rebate")
        let zero = try record("orderDetail.amount.rebate")
        XCTAssertEqual(zero.text, OrderVisualData.money(0), "INVALID「返利 ¥0」")
        XCTAssertEqual(count(ProductVisualPixels(image), in: zero.rect, near: rebateTone, tolerance: 24), 0,
                       "INVALID ¥0 墨棕")

        try await openDetail("detail_presale")
        XCTAssertNil(host?.probes["orderDetail.amount.rebate"], "预售只一格")
        XCTAssertEqual(try record("orderDetail.amount.paid").text, OrderVisualData.money(3000), "已付定金")

        try await openDetail("detail_price_compare_no_rebate")
        XCTAssertNil(host?.probes["orderDetail.amount.rebate"], "NO_REBATE 只实付一格")

        try await openDetail("detail_unknown")
        XCTAssertNil(host?.probes["orderDetail.amount.rebate"], "未知状态不显示返利 / 实返 / 扣回")
        XCTAssertEqual(try record("orderDetail.amount.paid").text, OrderVisualData.money(1990), "未知状态只显示实付")
        let texts = host?.probes.records.values.map(\.text) ?? []
        for sentinel: Int64 in [987_654, 88765, 77765] {
            XCTAssertFalse(texts.contains { $0.contains(OrderVisualData.money(sentinel)) }, "哨兵 \(sentinel) 不得出现")
        }

        try await openDetail("detail_null_money")
        let paidText = host?.probes["orderDetail.amount.paid"]?.text ?? ""
        XCTAssertFalse(paidText.contains("¥0"), "pay_amount_fen=null 不补 0（\(paidText)）")
        let rebateText = host?.probes["orderDetail.amount.rebate"]?.text ?? ""
        XCTAssertFalse(rebateText.contains(OrderVisualData.money(450)), "actual=null 不用 est 代替（\(rebateText)）")
    }

    /// 金额隐藏：返利 / 扣回为「****」，状态标题里「部分扣回 {z}」的 z 同样遮罩；实付不隐藏。先正后反。
    func testHiddenMasksRebateAndTitleAmount() async throws {
        try await openDetail("detail_part_clawed")
        XCTAssertTrue(try record("orderDetail.status.title").text.contains(OrderVisualData.money(400)),
                      "前提：未隐藏时标题带扣回金额")
        try await openDetail("detail_part_clawed", hidden: true)
        XCTAssertEqual(try record("orderDetail.amount.rebate").text, "****")
        XCTAssertFalse(try record("orderDetail.status.title").text.contains(OrderVisualData.money(400)), "标题里的 z 遮罩")
        XCTAssertEqual(try record("orderDetail.amount.paid").text, OrderVisualData.money(15900), "实付不隐藏")
    }

    // MARK: - 提示

    /// WAITING「预计 10 月结算」是紧跟金额的灰胶囊（高 22、次要底）；PAID 入账句是一行文字、没有胶囊。
    func testWaitingCreditPillAndPaidHintLine() async throws {
        let (_, image) = try await openDetail("detail_estimated")
        let pill = try rect("orderDetail.creditPill")
        assertNear(pill.height, 22, 1, "月份胶囊高 22")
        XCTAssertGreaterThanOrEqual(pill.minY, try rect("orderDetail.amount.rebate").maxY - 0.5, "胶囊紧跟金额")
        XCTAssertTrue(try record("orderDetail.creditPill.label").text.contains("10 月"), "预计 10 月结算")
        let fill = ProductVisualPixels(image).color(at: CGPoint(x: pill.maxX - 4, y: pill.midY))
        XCTAssertTrue(fill.near(ProductVisualPixels.RGB(CouliColor.backgroundMuted, dark: false), tolerance: 6),
                      "胶囊次要底（\(fill)）")

        try await openDetail("detail_price_compare_risk")
        XCTAssertNil(host?.probes["orderDetail.creditPill"], "PAID 没有月份胶囊")
        XCTAssertEqual(try record("orderDetail.hint").text, "确认收货后随联盟月度结算入账")
    }

    // MARK: - 原因区进状态卡（O24、G-O03）

    /// INVALID：「为什么没返利？」14（heading）→ 原因标题 → 说明，都在状态卡内（不是独立卡），在金额之后。新稿状态卡内不再画分隔线
    /// （原 `orderDetail.divider` 拿掉），原因区直接排在金额块（大金额 + 实付小字）之下。
    func testReasonInsideStatusCardBelowAmounts() async throws {
        try await openDetail("detail_no_rebate")
        let card = try rect("orderDetail.statusCard")
        let reason = try rect("orderDetail.reason")
        assertInside(reason, card, "原因区在状态卡内")
        XCTAssertNil(host?.probes["orderDetail.divider"], "新稿状态卡内没有分隔线")
        let amountsBottom = max(try rect("orderDetail.amount.rebate").maxY, try rect("orderDetail.amount.paid").maxY)
        XCTAssertGreaterThanOrEqual(reason.minY, amountsBottom - 0.5, "原因区在金额块之下")
        let heading = try record("orderDetail.reason.heading")
        XCTAssertEqual(heading.text, "为什么没返利？")
        assertNear(heading.baseFontSize, 14, 0.5, "heading 14")
        XCTAssertFalse(try record("orderDetail.reason.title").text.isEmpty, "原因标题")
        XCTAssertFalse(try record("orderDetail.reason.desc").text.isEmpty, "原因说明")
    }

    /// 扣回：没有「为什么没返利？」，标题一行 +「说明；已从余额扣除」一行。
    func testClawedBackReasonHasNoHeadingAndMentionsDeduction() async throws {
        try await openDetail("detail_clawed_back")
        XCTAssertNil(host?.probes["orderDetail.reason.heading"], "扣回不带「为什么没返利？」")
        XCTAssertTrue(try record("orderDetail.reason.desc").text.contains("已从余额扣除"))
    }

    /// PUNISH 只标题（G-O03；Android b r1 S2-4）：②（INVALID）不画代拟说明；⑧（扣回）保留「已从余额扣除」、不带代拟说明。
    func testPunishShowsTitleOnly() async throws {
        try await openDetail("detail_reason_02")
        XCTAssertFalse(try record("orderDetail.reason.title").text.isEmpty, "前提：PUNISH 标题在")
        let desc = host?.probes["orderDetail.reason.desc"]?.text ?? ""
        XCTAssertFalse(desc.contains("如有疑问可联系客服"), "PUNISH 不画代拟说明（\(desc)）")
        try await openDetail("detail_reason_08")
        let clawed = try record("orderDetail.reason.desc").text
        XCTAssertTrue(clawed.contains("已从余额扣除"), "扣回态保留「已从余额扣除」")
        XCTAssertFalse(clawed.contains("如有疑问可联系客服"), "扣回 PUNISH 不带代拟说明")
    }

    /// 差额 / 比价行：只显示原因标题（不由 est − actual 推「比预估少 ¥x」，G-O03）+「查看说明 ›」（配置了才有）命中 ≥ 44。
    func testDiffRowShowsReasonTitleOnlyWithHelpLink() async throws {
        try await openDetail("detail_settled")
        let diff = try record("orderDetail.diff")
        assertInside(diff.rect, try rect("orderDetail.statusCard"), "差额行在状态卡内")
        XCTAssertFalse(diff.text.contains("比预估少"), "差额金额无字段，不推算（\(diff.text)）")
        XCTAssertFalse(diff.text.contains(OrderVisualData.money(130)), "不显示 est − actual")
        assertHit(try rect("orderDetail.viewHelp"), covers: try rect("orderDetail.viewHelp.label"), "查看说明")
        try await openDetail("detail_price_compare_risk")
        XCTAssertNil(host?.probes["orderDetail.viewHelp"], "PAID 非比价不出「查看说明」，不画风险句（G-O03）")
    }

    // MARK: - 申诉中块（O26、G-O09、Android b r1 S2-1）

    func testAppealPendingBlockInsideCardWithoutInventedTime() async throws {
        try await openDetail("detail_appeal_pending")
        let card = try rect("orderDetail.statusCard")
        let appeal = try rect("orderDetail.appeal")
        assertInside(appeal, card, "申诉中块在状态卡内")
        XCTAssertGreaterThanOrEqual(appeal.minY, try rect("orderDetail.reason").maxY - 0.5, "在原因区下")
        XCTAssertEqual(try record("orderDetail.appeal.pill").text, "申诉中")
        XCTAssertEqual(try record("orderDetail.appeal.desc").text, "结果会通过站内信通知你", "不臆造提交时间（G-O03）")
        assertHit(try rect("orderDetail.appealProgress"), covers: try rect("orderDetail.appealProgress.label"),
                  "查看申诉进度")
        XCTAssertNil(host?.probes["orderDetail.action.appeal"], "fixture reason_action=[] → 没有【去申诉】")
        XCTAssertNil(host?.probes["orderDetail.reason.desc"], "INVALID + BLACKLIST + 申诉中：原因区只标题（画板）")
    }

    /// 只有画板明确的 INVALID + BLACKLIST + 申诉中省略说明；REFUND 申诉中仍保留原说明（不把单张画板推成通用规则）。
    func testAppealPendingKeepsDescriptionForOtherReasons() async throws {
        let refund = try OrderVisualData.change(OrderVisualData.detail("detail_no_rebate"), ["appeal_pending": true])
        try await openDetail(refund)
        XCTAssertNotNil(host?.probes["orderDetail.appeal"], "前提：申诉中块在")
        XCTAssertFalse((host?.probes["orderDetail.reason.desc"]?.text ?? "").isEmpty, "REFUND 申诉中保留原说明")
        try await openDetail("detail_blacklist")
        XCTAssertFalse((host?.probes["orderDetail.reason.desc"]?.text ?? "").isEmpty, "BLACKLIST 非申诉中保留说明")
    }

    /// G-O09：服务端在申诉中仍下发 APPEAL 时客户端不自行过滤（按钮只来自 reason.action）。
    func testAppealPendingDoesNotFilterServerAppealAction() async throws {
        let detail = try OrderVisualData.change(OrderVisualData.detail("detail_appeal_pending"),
                                                ["reason_action": ["APPEAL"]])
        try await openDetail(detail)
        XCTAssertNotNil(host?.probes["orderDetail.appeal"])
        XCTAssertNotNil(host?.probes["orderDetail.action.appeal"], "服务端下发 APPEAL 照常出【去申诉】")
    }

    // MARK: - 商品卡 / 时间线 / 问问 AI

    /// 商品卡：行尾 › 是「查看商品」独立目标（命中 ≥ 44）；标题块在图右、不省略；单号在右列、【复制】紧跟单号墨迹。分享其他商品：无查看商品、无复制。
    /// 测量说明：`orderDetail.viewProduct` 量在 `.padding(.trailing, -CouliSpacing.s3)` 之后，按钮自身（`couliHitTarget` 44 × 44）
    /// 向卡片右内边距（s4 = 16）外伸 s3 = 12，所以测量框宽 = 命中宽 − 12；命中宽按「测量宽 + 12」还原，外伸部分仍在卡内（12 < 16）。
    /// 标题现在由 `BadgedTitle` 画（平台实底标签 + 标题），`orderDetail.product.title` 量的是标题块容器、不带字号，字号不再在这里断言。
    func testProductCardViewProductAndCopy() async throws {
        let (_, image) = try await openDetail("detail_estimated")
        let card = try rect("orderDetail.product")
        let view = try rect("orderDetail.viewProduct")
        let chevron = try rect("orderDetail.viewProduct.label")
        let hitWidth = view.width + 12
        XCTAssertGreaterThanOrEqual(hitWidth, 43.5, "查看商品命中宽 = 测量宽 \(view.width) + 外伸 s3 12 ≥ 44")
        XCTAssertGreaterThanOrEqual(view.height, 43.5, "查看商品命中高 ≥ 44")
        XCTAssertLessThanOrEqual(view.maxX + 12, card.maxX + 0.5, "外伸 12 仍在商品卡内（卡右内边距 16）")
        XCTAssertTrue(view.insetBy(dx: -12, dy: 0).contains(chevron), "› 在命中区内")
        let titleBlock = try rect("orderDetail.product.title")
        let picture = try rect("orderDetail.product.image")
        XCTAssertGreaterThanOrEqual(titleBlock.minX, picture.maxX + 8, "标题块在图右（间距 s3 = 12，容差 4）")
        XCTAssertLessThanOrEqual(titleBlock.maxX, view.minX + 0.5, "标题块不压到行尾 ›")
        let number = try rect("orderDetail.product.number")
        let label = try rect("orderDetail.product.copy.label")
        XCTAssertGreaterThanOrEqual(number.minX, picture.maxX + 8, "单号在右列")
        XCTAssertGreaterThanOrEqual(number.minY, titleBlock.maxY - 0.5, "单号在标题块之下")
        assertHit(try rect("orderDetail.product.copy"), covers: label, "复制")
        let band = CGRect(x: number.minX, y: number.minY, width: max(0, label.minX - number.minX - 0.5),
                          height: number.height)
        let surface = ProductVisualPixels.RGB(CouliColor.backgroundSurface, dark: false)
        let ink = try XCTUnwrap(inkRight(ProductVisualPixels(image), in: band, background: surface))
        XCTAssertLessThanOrEqual(label.minX - ink, 16, "复制紧跟单号文字")

        try await openDetail("detail_share")
        XCTAssertNil(host?.probes["orderDetail.viewProduct"], "其他商品没有「查看商品」")
        XCTAssertNil(host?.probes["orderDetail.product.copy"], "分享单没有复制")
    }

    /// 时间线：每节点一个点（已发生 / 未发生）+ 节点间竖线。新稿【问问 AI】改为状态卡底部的入口行「问 AI 这笔订单」：在状态卡内、
    /// 商品卡之前；整行宽 = 状态卡宽 − 2 × 卡内边距 s4（16）；行高 ≥ 44；文字 17；行尾 ›，不再有 32 方块图标。
    func testTimelineNodesAndAskAIEntryRowInStatusCard() async throws {
        try await openDetail("detail_estimated")
        let timeline = try rect("orderDetail.timeline")
        for index in 0..<4 {
            let dot = try rect("orderDetail.timeline.dot.\(index)")
            assertNear(dot.width, 8, 1.5, "节点 \(index) 点 8")
            assertInside(dot, timeline, "节点 \(index) 在时间线卡内")
        }
        for index in 0..<3 {
            let rail = try rect("orderDetail.timeline.line.\(index)")
            XCTAssertLessThanOrEqual(rail.width, 1.5, "节点间 1 竖线")
            XCTAssertGreaterThanOrEqual(rail.minY, try rect("orderDetail.timeline.dot.\(index)").midY - 1)
        }
        let card = try rect("orderDetail.statusCard")
        let product = try rect("orderDetail.product")
        let ask = try rect("orderDetail.askAI")
        assertInside(ask, card, "问 AI 入口行在状态卡内")
        XCTAssertLessThanOrEqual(ask.maxY, product.minY + 0.5, "问 AI 在商品卡之前")
        XCTAssertLessThanOrEqual(product.maxY, timeline.minY + 0.5, "顺序：状态卡 → 商品卡 → 订单进度")
        assertNear(ask.width, card.width - 32, 1, "整行宽 = 状态卡宽 − 2 × 16")
        XCTAssertGreaterThanOrEqual(ask.height, 43.5, "整行一个目标 ≥ 44")
        let label = try record("orderDetail.askAI.label")
        XCTAssertEqual(label.text, "问 AI 这笔订单", "草稿键 order_detail.ask_ai_order")
        try assertFont("orderDetail.askAI.label", base: 17, "问 AI 文字")
        XCTAssertNil(host?.probes["orderDetail.askAI.icon"], "新稿没有 32 方块图标")
    }

    // MARK: - 页尾「订单帮助」（第 4 批新稿；负责人 2026-12-18 不做找回订单）

    /// UI-r3 statement.js orderPage 末尾 `panel(row('issues', '订单帮助') + …)`：每笔订单详情页尾一张整行可点的「订单帮助」卡。
    /// 普通状态与未知状态都有（未知状态只去掉写动作，帮助入口不是写动作）：在状态卡 / 商品卡 / 订单进度卡（有则）之下、是内容列里
    /// 最后一块（下缘 = 内容列下缘 − 内边距 16）、左右与其他卡同在内容列内（内容列 ± 16）；整行一个目标 ≥ 44 且包住文字；
    /// 文字「订单帮助」17（body）；与其他卡不重叠。旧响应的 CLAIM 已忽略、不出卡内按钮，页尾这一行是订单帮助的唯一入口。
    func testHelpCardIsLastBelowTimelineInContentColumn() async throws {
        for name in ["detail_estimated", "detail_settled", "detail_no_rebate", "detail_unknown"] {
            try await openDetail(name, canvas: .init(height: 1400))
            if name == "detail_estimated" {
                XCTAssertNotNil(host?.probes["orderDetail.timeline"], "前提：\(name) 有订单进度卡")
            }
            let content = try rect("orderDetail.content")
            let help = try rect("orderDetail.help")
            let label = try record("orderDetail.help.label")
            XCTAssertEqual(label.text, "订单帮助", "\(name) 页尾文字（OrderKeys.helpEntry）")
            try assertFont("orderDetail.help.label", base: 17, "\(name) 订单帮助文字")
            assertHit(help, covers: label.rect, "\(name) 订单帮助整行")
            assertNear(help.minX, content.minX + 16, 1, "\(name) 左边与内容列对齐（内边距 16）")
            assertNear(help.maxX, content.maxX - 16, 1, "\(name) 右边与内容列对齐（内边距 16）")
            assertNear(help.maxY, content.maxY - 16, 1, "\(name) 是内容列最后一块")
            for other in ["orderDetail.statusCard", "orderDetail.product", "orderDetail.timeline"] {
                guard let card = host?.probes[other]?.rect else { continue }
                XCTAssertGreaterThanOrEqual(help.minY, card.maxY - 0.5, "\(name) 在 \(other) 之下")
                assertDisjoint(help, card, "\(name) 与 \(other) 不重叠")
            }
        }
    }
}

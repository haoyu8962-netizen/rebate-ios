@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import SwiftUI
import UIKit
import XCTest

/// APP-08v-a 订单卡（第 4 批新稿 UI-r3「我的订单」；G-O02 资金红线、G21 金额隐藏；复制收进长按菜单与读屏动作）。
@MainActor
final class OrderListVisualCardTests: OrderVisualTestCase {
    private let tall = OrderVisualHost.Canvas(height: 1740)
    private let ids = ["A", "B", "M", "C", "J"]

    // MARK: - 卡片（第 4 批新稿「我的订单」：首行状态 + 尾号 → 64 图 + 右列标题 / 付款时间 → 一个金额）

    /// 首行：状态圆点 8（CouliSpacing.s2）+ 状态文字 14 左对齐到卡片内容左缘（卡片内边距 16 = CouliSpacing.s4）；
    /// 右侧「尾号 xxxx」12 右对齐到内容右缘、与状态同一行（默认宽度）；自购单只写后 4 位，不再写完整单号。
    func testCardHeaderStatusLeftTailRight() async throws {
        try await openList(listScript(), canvas: tall)
        let numbers = try Dictionary(uniqueKeysWithValues: OrderVisualData.items(OrderVisualData.page("list_self"))
            .compactMap { item in (item["order_id"] as? String).map { ($0, item["order_no"] as? String ?? "") } })
        for id in ids {
            let card = try rect("order.card.\(id)")
            let dot = try rect("order.card.\(id).status.icon")
            let label = try record("order.card.\(id).status.label")
            let tail = try record("order.card.\(id).number")
            assertNear(dot.width, 8, 0.5, "卡 \(id) 状态点 8（CouliSpacing.s2）")
            assertNear(dot.height, 8, 0.5, "卡 \(id) 状态点 8（CouliSpacing.s2）")
            assertNear(dot.minX, card.minX + 16, 1, "卡 \(id) 状态点左对齐内容左缘（卡内边距 16）")
            assertNear(label.rect.minX, dot.maxX + 8, 1, "卡 \(id) 状态文字紧跟圆点（间距 CouliSpacing.s2 = 8）")
            assertNear(dot.midY, label.rect.midY, 1, "卡 \(id) 圆点与状态文字竖向居中对齐")
            assertNear(label.baseFontSize, 14, 0.5, "卡 \(id) 状态文字 14（footnote）")
            try assertFont("order.card.\(id).number", base: 12, "卡 \(id) 尾号")
            assertNear(tail.rect.maxX, card.maxX - 16, 1, "卡 \(id) 尾号右对齐内容右缘（卡内边距 16）")
            XCTAssertTrue(sameRow(tail.rect, label.rect), "卡 \(id) 尾号与状态同一行（默认宽度放得下）")
            let full = try XCTUnwrap(numbers[id], "前提：卡 \(id) 有完整单号")
            XCTAssertTrue(tail.text.hasSuffix(String(full.suffix(4))), "卡 \(id) 写尾号后 4 位（\(tail.text)）")
            XCTAssertFalse(tail.text.contains(full), "卡 \(id) 卡上不再写完整单号（进详情看）：\(tail.text)")
        }
    }

    /// 商品块：64 图左（内容左缘）；右列在图右 12（CouliSpacing.s3）：平台标签 + 标题（最多两行，不撑破卡）→ 下隔 4（CouliSpacing.s1）付款时间 12；
    /// 件数、分隔线已不在卡上；末行金额在商品块下 12（卡片竖向间距 CouliSpacing.s3）、左对齐内容左缘。
    func testCardProductBlockRightColumnThenOneAmountRow() async throws {
        try await openList(listScript(), canvas: tall)
        for id in ids {
            let card = try rect("order.card.\(id)")
            let picture = try rect("order.card.\(id).image")
            assertNear(picture.width, 64, 0.5, "卡 \(id) 商品图 64")
            assertNear(picture.height, 64, 0.5, "卡 \(id) 商品图 64")
            assertNear(picture.minX, card.minX + 16, 1, "卡 \(id) 商品图左对齐内容左缘")
            let title = try rect("order.card.\(id).title")
            assertNear(title.minX, picture.maxX + 12, 1, "卡 \(id) 右列在图右 12（CouliSpacing.s3）")
            assertNear(title.minY, picture.minY, 1, "卡 \(id) 右列与图顶对齐")
            // 标题框是「平台标签 + 标题」整段（BadgedTitle，盒测量、无字号）：两行上限 = 2 × 14 × 1.6
            XCTAssertLessThanOrEqual(title.height, 2 * 14 * 1.6, "卡 \(id) 标题最多两行（lineLimit 2，省略不撑高）")
            XCTAssertLessThanOrEqual(title.maxX, card.maxX - 16 + 0.5, "卡 \(id) 标题不越过内容右缘")
            let time = try rect("order.card.\(id).time")
            try assertFont("order.card.\(id).time", base: 12, "卡 \(id) 付款时间")
            assertNear(time.minX, title.minX, 0.5, "卡 \(id) 付款时间与标题左对齐（同一列）")
            XCTAssertGreaterThanOrEqual(time.minY, title.maxY + 4 - 0.5, "卡 \(id) 标题 → 下隔 4 付款时间")
            for gone in ["quantity", "divider", "copy", "copy.label"] {
                XCTAssertNil(host?.probes["order.card.\(id).\(gone)"], "卡 \(id) 新稿卡上没有 \(gone)")
            }
            let side = ["right", "left"].first { host?.probes["order.card.\(id).amount.\($0).label"] != nil }
            if let side {
                let label = try rect("order.card.\(id).amount.\(side).label")
                XCTAssertGreaterThanOrEqual(label.minY, max(picture.maxY, time.maxY) + 12 - 0.5,
                                            "卡 \(id) 金额行在商品块下 12（CouliSpacing.s3）")
                assertNear(label.minX, card.minX + 16, 1, "卡 \(id) 金额行左对齐内容左缘")
            }
        }
    }

    /// 复制收进长按菜单与读屏自定义动作（A11yOrderTests 核读法）：卡上没有【复制】按钮与测量；分享单尾号位置写服务端脱敏号原样，同样没有复制。
    func testCopyLeavesCardAndShareShowsMaskedNumberAsIs() async throws {
        try await openList(listScript(), canvas: tall)
        for id in ids {
            XCTAssertNotNil(host?.probes["order.card.\(id).number"], "前提：卡 \(id) 有尾号")
            XCTAssertNil(host?.probes["order.card.\(id).copy"], "卡 \(id) 卡上没有【复制】目标（复制在长按菜单）")
            XCTAssertNil(host?.probes["order.card.\(id).copy.label"], "卡 \(id) 卡上没有【复制】字")
        }
        try await openList(listScript(), scope: "share", waitFor: "order.card.E", images: [])
        XCTAssertEqual(try record("order.card.E.number").text, "3712****67", "分享单写服务端脱敏号原样（不截取尾号）")
        for id in ["E", "OTHER", "F", "G"] {
            XCTAssertNil(host?.probes["order.card.\(id).copy"], "分享单 \(id) 没有【复制】")
        }
    }

    /// 一个金额（新稿）：有返利类格写返利类格（17 = body，600），已付定金写定金；实付不在卡上（进详情看，整卡读屏仍读）；PAID 单值不造区间（G-O02）。
    func testCardShowsOneAmountRebateOrDeposit() async throws {
        let (_, image) = try await openList(listScript(), canvas: tall)
        let surface = ProductVisualPixels.RGB(CouliColor.backgroundSurface, dark: false)
        try assertAmountInkFillsFrame("order.card.A.amount.right", image: image, background: surface, "A 预估返字形完整")
        let right = try record("order.card.A.amount.right")
        XCTAssertEqual(right.text, OrderVisualData.money(123), "A 预估返单值")
        XCTAssertFalse(right.text.contains("–") || right.text.contains("-"), "PAID 不造区间（G-O02）")
        assertNear(right.baseFontSize, 17, 0.5, "金额 17")
        try assertFont("order.card.A.amount.right.label", base: 17, "金额标签 17")
        XCTAssertTrue(sameRow(try rect("order.card.A.amount.right.label"), right.rect), "默认宽度标签与金额同一行")
        XCTAssertEqual(try record("order.card.C.amount.right").text, OrderVisualData.money(450), "C 等待结算写预估返")
        XCTAssertEqual(try record("order.card.J.amount.right").text, OrderVisualData.money(0), "J 已失效写「返利 ¥0」（固定值）")
        XCTAssertEqual(try record("order.card.B.amount.left").text, OrderVisualData.money(3000), "B 已付定金照常写定金")
        XCTAssertNil(host?.probes["order.card.B.amount.right"], "B 定金阶段没有返利格")
        for id in ids {
            let written = ["left", "right"].filter { host?.probes["order.card.\(id).amount.\($0)"] != nil }
            XCTAssertLessThanOrEqual(written.count, 1, "卡 \(id) 只写一个金额（\(written)）")
        }
        for id in ["A", "C", "J"] {
            XCTAssertNil(host?.probes["order.card.\(id).amount.left"], "卡 \(id) 实付不在卡上（进详情看）")
        }
    }

    /// 资金红线：null 不补 0；UNKNOWN / NO_REBATE 不写任何金额（详情仍有实付小字，见 OrderDetail 用例）；已结算 / 推广收益无字段只标签（G-O02）；
    /// INVALID 不显示 est；非零 est 哨兵不泄漏。
    func testAmountsAreNeverInventedFromOtherFields() async throws {
        try await openList(listScript(), canvas: tall)
        XCTAssertNotNil(host?.probes["order.card.A.amount.right"], "前提：普通 PAID 卡有返利格测量")
        let texts = host?.probes.records.values.map(\.text) ?? []
        for sentinel: Int64 in [987_654, 765_432] {
            XCTAssertFalse(texts.contains(OrderVisualData.money(sentinel)), "est 哨兵 \(sentinel) 不得显示")
        }
        for suffix in ["amount.right", "amount.left", "amount.right.label", "amount.left.label"] {
            XCTAssertNil(host?.probes["order.card.M.\(suffix)"], "未知状态不写金额（\(suffix)）")
        }
        XCTAssertFalse(texts.contains(OrderVisualData.money(1990)), "未知状态卡上不写实付")

        // v2（实现交回 T1）：分享列表 4 张卡，G 在 844 画布之外，列表按需建行不会创建它；与 OrdersShare-v2 画板同高 1492
        try await openList(listScript(), scope: "share", canvas: .init(height: 1492), waitFor: "order.card.G",
                           images: [])
        for id in ["F", "G"] {
            let value = host?.probes["order.card.\(id).amount.right"]?.text ?? ""
            XCTAssertFalse(value.contains("¥"), "卡 \(id) 推广收益无字段：只显示标签，不显示金额（G-O02），实际「\(value)」")
            XCTAssertNotNil(host?.probes["order.card.\(id).amount.right.label"], "卡 \(id) 推广收益标签仍在")
        }

        var script = try listScript()
        script.pages["self"] = try .data(OrderVisualData.page("null_amounts"))
        try await openList(script, waitFor: "order.card.NULL", images: [])
        for side in ["left", "right"] {
            let value = host?.probes["order.card.NULL.amount.\(side)"]?.text ?? ""
            XCTAssertFalse(value.contains("¥0") || value == "0", "null 金额不补 0（\(side)：\(value)）")
        }

        script = try listScript()
        script.pages["self"] = try .data(OrderVisualData.statusPage("NO_REBATE"))
        try await openList(script, waitFor: "order.card.STATUS_NO_REBATE.status", images: [])
        for suffix in ["amount.right", "amount.left", "amount.right.label", "amount.left.label"] {
            XCTAssertNil(host?.probes["order.card.STATUS_NO_REBATE.\(suffix)"], "本单无返利不写金额（\(suffix)）")
        }
        let noRebate = host?.probes.records.values.map(\.text) ?? []
        for fen: Int64 in [123, 4560] {
            XCTAssertFalse(noRebate.contains(OrderVisualData.money(fen)), "本单无返利卡上不出现 \(fen) 分")
        }
    }

    /// 金额隐藏：先确认可见，再隐藏——返利类「****」（不带 ¥、位数、正负号），已付定金照常（G21）。
    /// 实付不在卡上，「实付不隐藏」由整卡读法核（OrderListVisualUITests.testHiddenAmountsAreReadAsHidden）。
    func testHiddenMasksRebateOnlyKeepsDeposit() async throws {
        try await openList(listScript(), canvas: tall)
        XCTAssertEqual(try record("order.card.A.amount.right").text, OrderVisualData.money(123), "前提：未隐藏时可见")
        try await openList(listScript(), canvas: tall, hidden: true)
        XCTAssertEqual(try record("order.card.A.amount.right").text, "****", "返利类隐藏为 ****")
        XCTAssertEqual(try record("order.card.C.amount.right").text, "****")
        XCTAssertNotNil(host?.probes["order.card.A.amount.right.label"], "隐藏只遮金额，标签照常")
        XCTAssertEqual(try record("order.card.B.amount.left").text, OrderVisualData.money(3000), "已付定金不隐藏")
        let texts = host?.probes.records.values.map(\.text) ?? []
        XCTAssertFalse(texts.contains(OrderVisualData.money(123)), "隐藏后不得再画出原返利")
        XCTAssertFalse(texts.contains(OrderVisualData.money(450)), "隐藏后不得再画出原返利")
    }

    /// 状态（12 态逐个）：状态点 8 的颜色按色调（已结算成功色、已扣回错误色、已失效 / 无返利 / 未知次文字色、其余强调色，OrderTone）；
    /// 状态文字 14；金额按新稿只写一个：定金写定金、预估 / 已结算 / 扣回 / 失效写返利类格（无字段只标签）、无返利与未知不写。像素取圆点中心。
    func testStatusDotColorAndOneAmountPerStatus() async throws {
        enum Amount: Equatable {
            case left(Int64), right(Int64), rightLabelOnly, none
        }
        let success = CouliColor.statusSuccessText
        let error = CouliColor.statusErrorText
        let muted = CouliColor.textSecondary
        let accent = CouliColor.brandEmphasis
        let expectations: [String: (Color, Amount)] = [
            "DEPOSIT_PAID": (accent, .left(4560)), "PAID": (accent, .right(123)), "WAITING": (accent, .right(123)),
            "CREDITING": (accent, .right(123)), "RIGHTS_PENDING": (accent, .right(123)),
            "REVIEWING": (accent, .right(123)), "NO_REBATE": (muted, .none), "INVALID": (muted, .right(0)),
            "FUTURE_STATUS": (muted, .none), "CLAWED_BACK": (error, .rightLabelOnly),
            "CREDITED": (success, .rightLabelOnly), "CREDITED_PART_CLAWED": (success, .rightLabelOnly),
        ]
        for status in expectations.keys.sorted() {
            let (tone, amount) = try XCTUnwrap(expectations[status])
            let page = try OrderVisualData.statusPage(status)
            let id = try XCTUnwrap(OrderVisualData.items(page).first?["order_id"] as? String)
            var script = try listScript()
            script.pages["self"] = .data(page)
            let (_, image) = try await openList(script, waitFor: "order.card.\(id).status", images: [])
            let dot = try rect("order.card.\(id).status.icon")
            assertNear(dot.width, 8, 0.5, "\(status) 状态点 8")
            let fill = ProductVisualPixels(image).color(at: CGPoint(x: dot.midX, y: dot.midY))
            XCTAssertTrue(fill.near(ProductVisualPixels.RGB(tone, dark: false), tolerance: 14),
                          "\(status) 状态点色调（实际 \(fill)）")
            try assertFont("order.card.\(id).status.label", base: 14, "\(status) 状态文字")
            let prefix = "order.card.\(id).amount."
            switch amount {
            case let .left(fen):
                XCTAssertEqual(try record(prefix + "left").text, OrderVisualData.money(fen), "\(status) 写定金")
                XCTAssertNil(host?.probes[prefix + "right"], "\(status) 不写返利格")
            case let .right(fen):
                XCTAssertEqual(try record(prefix + "right").text, OrderVisualData.money(fen), "\(status) 写返利类格")
                XCTAssertNil(host?.probes[prefix + "left"], "\(status) 实付不在卡上")
            case .rightLabelOnly:
                XCTAssertNotNil(host?.probes[prefix + "right.label"], "\(status) 返利类标签在")
                XCTAssertNil(host?.probes[prefix + "right"], "\(status) 字段为 null：只标签、不补金额（G-O02）")
                XCTAssertNil(host?.probes[prefix + "left"], "\(status) 实付不在卡上")
            case .none:
                for suffix in ["left", "right", "left.label", "right.label"] {
                    XCTAssertNil(host?.probes[prefix + suffix], "\(status) 不写金额（\(suffix)）")
                }
            }
        }
    }

    /// 占位图：普通无图仍「商品图」；分享单其他商品为文档图标占位，不写「商品图」（brief-android O14）。
    func testOtherProductPlaceholderIsDocumentIcon() async throws {
        let (_, image) = try await openList(listScript(), scope: "share", waitFor: "order.card.OTHER", images: [])
        XCTAssertEqual(host?.probes["order.card.F.placeholder"]?.text, "商品图", "前提：普通无图占位写「商品图」")
        XCTAssertNil(host?.probes["order.card.OTHER.placeholder"], "其他商品不写「商品图」")
        let icon = try rect("order.card.OTHER.placeholderIcon")
        assertInside(icon, try rect("order.card.OTHER.image"), "文档图标在 64 占位块内")
        let nearest = await nearestIcon(
            image, in: icon, candidates: ["doc.text", "photo", "questionmark.circle"],
            background: CouliColor.backgroundPlaceholder, dark: false
        )
        XCTAssertEqual(nearest, "doc.text", "其他商品占位为文档图标")
    }
}

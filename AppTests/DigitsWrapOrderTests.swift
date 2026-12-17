@testable import Couli
import DesignSystem
import Foundation
import Orders
import SwiftUI
import UIKit
import XCTest

/// FU-IOS-NUM-WRAP ①（QA-11 iOS #1：`Orders-font200-w320-light`、`Orders-font200-w390-dark`、
/// `OrderDetailEstimated-v2-font200-w320-light` 订单号被拆成「3741 / 234567890 / 123456」）：详情商品卡的「订单号 + 复制」行
/// （`OrderListNumber`）四档下 19 位单号不在中间断；第 4 批新稿列表卡只写尾号，同一判据（判据见 `DigitsRunJudge`）。
/// ADAPT-CHECK ①：详情【复制】在大字号下要像按钮（判据见 `TextButtonJudge`）；列表右上「订单帮助」改为图标按钮，核命中区。
@MainActor
final class DigitsWrapOrderTests: OrderVisualTestCase {
    private func stressScript() throws -> OrderVisualStub.Script {
        var script = try listScript()
        script.pages["self"] = try .data(OrderVisualData.page("stress"))
        return script
    }

    private func canvas(_ tier: DigitsRunJudge.Tier) -> OrderVisualHost.Canvas {
        OrderVisualHost.Canvas(width: tier.width, height: tier.accessibility ? 2400 : 1200, dark: tier.dark,
                               size: tier.size)
    }

    // MARK: - 订单号

    /// 第 4 批新稿：列表卡只写「尾号 xxxx」（完整单号进详情）。四档下尾号仍按同一判据不在中间断、在卡内。
    func testListOrderNumberNeverBreaksAllTiers() async throws {
        for tier in DigitsRunJudge.tiers {
            let (page, _) = try await openList(stressScript(), canvas: canvas(tier),
                                               waitFor: "order.card.STRESS.number", images: [])
            let item = try record("order.card.STRESS.number")
            let card = try rect("order.card.STRESS")
            XCTAssertTrue(item.text.hasSuffix("3456") && !item.text.contains("3741234567890123456"),
                          "\(tier.name)：前提——压力卡写尾号 3456、不写完整 19 位（\(item.text)）")
            let problems = DigitsRunJudge.problems(item, container: card, window: page.window, tier: tier)
            XCTAssertEqual(problems, [], "列表 \(tier.name)")
        }
    }

    func testDetailOrderNumberNeverBreaksAllTiers() async throws {
        for tier in DigitsRunJudge.tiers {
            let (page, _) = try await openDetail("detail_estimated", canvas: canvas(tier))
            _ = await page.stable { host, _ in host.probes["orderDetail.product.number"] != nil }
            let item = try record("orderDetail.product.number")
            let card = try rect("orderDetail.product")
            let problems = DigitsRunJudge.problems(item, container: card, window: page.window, tier: tier)
            XCTAssertEqual(problems, [], "详情 \(tier.name)")
        }
    }

    /// v4（D10-1265，本线定非金额也带提示）：横滑的档必须有截断提示、放得下的档没有。第 4 批新稿列表只写尾号，四档都放得下——
    /// 列表四档一律不横滑、没有提示；19 位完整单号的横滑档改在详情商品卡核（同一 `OrderListNumber`），至少一档横滑。
    func testListOrderNumberScrollHintOnlyWhenScrolling() async throws {
        var scrolledTiers: [String] = []
        for tier in DigitsRunJudge.tiers {
            let (page, image) = try await openList(stressScript(), canvas: canvas(tier),
                                                   waitFor: "order.card.STRESS.number", images: [])
            let id = "order.card.STRESS.number"
            let outcome = try ScrollHintJudge.judge("\(tier.name) 尾号", text: rect(id),
                                                    hint: page.probes[id + ".scrollHint"],
                                                    container: rect("order.card.STRESS"),
                                                    shot: ScrollHintJudge.Shot(image: image, window: page.window))
            var problems = outcome.problems
            if outcome.scrolled {
                problems.append("\(tier.name)：列表尾号不该横滑")
            }
            XCTAssertEqual(problems, [], "列表尾号 \(tier.name)")

            let (detailPage, _) = try await openDetail("detail_estimated", canvas: canvas(tier))
            let shot = await detailPage.stable { host, _ in host.probes["orderDetail.product.number"] != nil }
            let detailID = "orderDetail.product.number"
            let detail = try ScrollHintJudge.judge(
                "\(tier.name) 详情单号", text: rect(detailID), hint: detailPage.probes[detailID + ".scrollHint"],
                container: rect("orderDetail.product"),
                shot: ScrollHintJudge.Shot(image: XCTUnwrap(shot), window: detailPage.window)
            )
            var detailProblems = detail.problems
            if detail.scrolled {
                scrolledTiers.append(tier.name)
            }
            if !tier.accessibility, detail.scrolled {
                detailProblems.append("\(tier.name)：正常档详情单号不该横滑")
            }
            XCTAssertEqual(detailProblems, [], "详情单号截断提示 \(tier.name)")
        }
        XCTAssertFalse(scrolledTiers.isEmpty, "前提：四档里至少一档详情单号横滑")
    }

    // MARK: - ADAPT-CHECK ① 光秃文字按钮

    /// 【复制】：第 4 批新稿列表卡上没有（收进长按菜单）；详情商品卡的【复制】在 320 宽 + 200% 与 390 + 200% 下命中 ≥ 44，
    /// 字折行或不在单号那一行（换到下一行）时要有描边或底色。
    func testCopyLooksLikeButtonWhenWrappedAtLargeText() async throws {
        for width: CGFloat in [320, 390] {
            let tier = DigitsRunJudge.Tier(name: "\(Int(width)) + 200%", width: width, size: .accessibility3,
                                           dark: false)
            try await openList(stressScript(), canvas: canvas(tier), waitFor: "order.card.STRESS.number", images: [])
            XCTAssertNil(host?.probes["order.card.STRESS.copy"], "列表卡上没有【复制】\(tier.name)")
            let (detailPage, _) = try await openDetail("detail_estimated", canvas: canvas(tier))
            let detail = await detailPage.stable { host, _ in host.probes["orderDetail.product.copy"] != nil }
            try assertCopy(prefix: "orderDetail.product", image: XCTUnwrap(detail), name: "详情【复制】\(tier.name)")
        }
    }

    /// 列表标题行右上「订单帮助」（第 4 批新稿改为信息图标按钮，不再是会折行的文字）：200% 下图标在标题行内、命中 ≥ 44 且包住图标，
    /// 与搜索 / 眼睛命中区不重叠。
    func testFindEntryLooksLikeButtonAtLargeText() async throws {
        for width: CGFloat in [320, 390] {
            let tier = DigitsRunJudge.Tier(name: "\(Int(width)) + 200%", width: width, size: .accessibility3,
                                           dark: false)
            try await openList(listScript(), canvas: canvas(tier), waitFor: "orders.findEntry.label", images: [])
            let icon = try record("orders.findEntry.label")
            XCTAssertEqual(icon.role, "icon", "\(tier.name)：右上订单帮助是图标（没有会折行的文字）")
            let hit = try rect("orders.findEntry")
            assertHit(hit, covers: icon.rect, "\(tier.name) 订单帮助")
            assertInside(hit, try rect("orders.titleRow"), "\(tier.name)：订单帮助在标题行内")
            for other in ["orders.searchToggle", "orders.mask.hit"] {
                assertDisjoint(hit, try rect(other), "\(tier.name)：订单帮助与 \(other) 命中区不重叠")
            }
        }
    }

    private func assertCopy(prefix: String, image: UIImage, name: String, file: StaticString = #filePath,
                            line: UInt = #line) throws {
        let label = try record(prefix + ".copy.label", file: file, line: line)
        let number = try record(prefix + ".number", file: file, line: line)
        // 所属行 = 单号末行（单号整段一行时就是单号框）
        let lineHeight = DigitsRunJudge.lineHeight(number.fontSize)
        let anchor = CGRect(x: number.rect.minX, y: max(number.rect.minY, number.rect.maxY - lineHeight * 1.5),
                            width: number.rect.width, height: min(number.rect.height, lineHeight * 1.5))
        let problems = try TextButtonJudge.problems(
            label: label, hit: rect(prefix + ".copy", file: file, line: line),
            anchorRow: anchor, image: image, name: name
        )
        XCTAssertEqual(problems, [], file: file, line: line)
    }
}

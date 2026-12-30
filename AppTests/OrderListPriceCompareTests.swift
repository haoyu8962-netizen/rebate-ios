@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import SwiftUI
import UIKit
import XCTest

/// 订单列表卡的「比价订单」标识（BR-TEXT-02「比价订单标识」、BR-TEXT-03「比价订单」行、app-order-list.md）：真实 App 组装 + 假服务。
/// 约定测量编号 `order.card.<id>.compareTag`（同卡上其他测量的命名）。卡上可见文字不单独进读屏，标识并入整卡读法。
@MainActor
final class OrderListPriceCompareTests: OrderVisualTestCase {
    private struct Scope {
        let scope: String
        let name: String
        let last: String
        let flags: [String: Any]
    }

    private struct Change {
        let before: Bool
        let detail: Any
        let after: Bool
    }

    private let tag = "比价订单"

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    // MARK: - 工具

    /// 共用页 + 每张卡的 is_price_compare（不在 `flags` 里 = 不带字段）。不带翻页游标，请求数固定。
    private func page(_ name: String, _ flags: [String: Any] = [:]) throws -> [String: Any] {
        let source = try OrderVisualData.page(name)
        let items = OrderVisualData.items(source).map { item in
            let flag = (item["order_id"] as? String).flatMap { flags[$0] }
            return flag.map { OrderVisualData.change(item, ["is_price_compare": $0]) } ?? item
        }
        return OrderVisualData.change(source, ["items": items, "next_cursor": NSNull()])
    }

    /// 屏上各卡的状态与金额文字。
    private func statusAndMoney() -> [String: String] {
        (host?.probes.records ?? [:]).filter { id, _ in
            id.hasPrefix("order.card.") && (id.contains(".status.label") || id.contains(".amount."))
        }.mapValues(\.text)
    }

    /// 卡 → 卡内各读屏停留点的读法（无障碍树按当前页面现取，不受上一个页面的测量影响）。
    private func spoken(_ page: OrderVisualHost, _ id: String) throws -> [String] {
        try A11yTree.elements(XCTUnwrap(page.window)).filter { $0.inside("order.card.\(id)") }.map(\.label)
    }

    private func listReads() -> Int {
        OrderVisualStub.orderRequests.filter { $0.path == "/v1/orders" }.count
    }

    // MARK: - 显示

    /// 自购、分享都只在明确 true 时出标识；没有「查看说明」；状态、金额、查询与不带字段时一致。
    func testTagShowsOnlyForExplicitTrueInBothScopes() async throws {
        let canvas = OrderVisualHost.Canvas(height: 2200)
        let scopes = [
            // J 不带字段
            Scope(scope: "self", name: "list_self", last: "J",
                  flags: ["A": true, "B": true, "M": false, "C": NSNull()]),
            Scope(scope: "share", name: "list_share", last: "G",
                  flags: ["E": true, "OTHER": true, "F": false, "G": NSNull()]),
        ]
        for item in scopes {
            let last = "order.card.\(item.last)"
            var script = try listScript()
            script.pages[item.scope] = try .data(page(item.name))
            try await openList(script, scope: item.scope, canvas: canvas, waitFor: last, images: [])
            let plain = statusAndMoney()
            let requests = OrderVisualStub.orderRequests
            XCTAssertFalse(plain.isEmpty, "前提：有状态与金额测量")

            let flagged = try page(item.name, item.flags)
            script.pages[item.scope] = .data(flagged)
            let (shown, _) = try await openList(script, scope: item.scope, canvas: canvas, waitFor: last, images: [])
            for id in OrderVisualData.items(flagged).compactMap({ $0["order_id"] as? String }) {
                let expected = item.flags[id] as? Bool == true
                let name = "\(item.scope) 卡 \(id)"
                XCTAssertEqual(shown.probes["order.card.\(id).compareTag"] != nil, expected, "\(name)：标识")
                let labels = try spoken(shown, id)
                XCTAssertEqual(labels.count, 1, "\(name)：标识不另加停留点或入口：\(labels)")
                XCTAssertEqual(labels.contains { $0.contains(tag) }, expected, "\(name)：整卡读法 \(labels)")
            }
            let labels = try A11yTree.elements(XCTUnwrap(shown.window)).map(\.label)
            let texts = labels + shown.probes.records.values.map(\.text)
            XCTAssertFalse(texts.contains { $0.contains("查看说明") }, "\(item.scope)：列表不带「查看说明」")
            XCTAssertEqual(statusAndMoney(), plain, "\(item.scope)：状态与金额不变")
            XCTAssertEqual(OrderVisualStub.orderRequests, requests, "\(item.scope)：查询不变")
        }
    }

    // MARK: - 缓存与详情返回

    func testTagSurvivesOfflineCache() async throws {
        var script = try listScript()
        script.pages["self"] = try .data(page("list_self", ["A": true, "B": false]))
        let shown = try fresh(script)
        try await shown.prepareStale(.init(height: 2200))
        _ = await shown.stable { host, _ in host.probes["orders.stale"] != nil }
        XCTAssertNotNil(shown.probes["order.card.A.compareTag"], "断网缓存仍有标识")
        XCTAssertTrue(try spoken(shown, "A").contains { $0.contains(tag) })
        XCTAssertFalse(try spoken(shown, "B").contains { $0.contains(tag) })
    }

    /// 看过详情再回列表：标识按详情的新值出现或撤掉，状态金额不变，不重新请求列表。
    func testReturningFromDetailUpdatesTag() async throws {
        let cases = [
            Change(before: false, detail: true, after: true), Change(before: true, detail: false, after: false),
            Change(before: true, detail: NSNull(), after: false),
        ]
        for item in cases {
            let name = "\(item.before) → \(item.detail)"
            var script = try listScript()
            script.pages["self"] = try .data(page("list_self", ["A": item.before]))
            // 这份详情的编号、状态、金额与列表卡 A 相同
            let detail = try OrderVisualData.detail("detail_price_compare_risk")
            script.details["A"] = .data(OrderVisualData.change(detail, ["is_price_compare": item.detail]))
            let (shown, _) = try await openList(script, images: [])
            let money = statusAndMoney().filter { $0.key.hasPrefix("order.card.A.") }
            XCTAssertEqual(try spoken(shown, "A").contains { $0.contains(tag) }, item.before, "\(name)：进详情前")
            let reads = listReads()

            try await shown.showDetail("A")
            _ = await shown.stable { host, _ in
                host.orders.details.values.contains { $0.controller?.snapshot.phase == .content }
            }
            shown.fixture.routing.router.path.removeAll()
            await shown.showList()
            _ = await shown.stable { host, _ in
                (try? self.spoken(host, "A").isEmpty) == false
            }
            let labels = try spoken(shown, "A")
            XCTAssertEqual(labels.contains { $0.contains(tag) }, item.after, "\(name)：返回列表 \(labels)")
            if item.after {
                XCTAssertNotNil(shown.probes["order.card.A.compareTag"], "\(name)：返回后标识可见")
            }
            XCTAssertEqual(statusAndMoney().filter { $0.key.hasPrefix("order.card.A.") }, money, "\(name)：状态与金额")
            XCTAssertEqual(listReads(), reads, "\(name)：不重新请求列表")
        }
    }

    // MARK: - 窄屏与大字号

    /// 320 宽，默认字号与 200%，自购（尾号）与分享（脱敏号）：标识整段在卡内、描边中性、不压其他内容，金额仍完整。
    func testTagFitsNarrowCardAtLargeType() async throws {
        let stress = try page("stress", ["STRESS": true])
        var masked = try XCTUnwrap(OrderVisualData.items(stress).first)
        masked["order_no"] = nil
        masked["masked_order_no"] = "3741****3456"
        let share = OrderVisualData.change(stress, ["items": [masked]])
        for size: DynamicTypeSize in [.large, .accessibility3] {
            // 同字号下不受宽度限制的标识（详情用的同款 CouliTag），量「没被挤窄、没折行裁字」
            let sample = CouliTag(tag, style: .outline).fixedSize().couliProbe("ref", role: "tag")
                .environment(\.dynamicTypeSize, size)
            let (_, probes) = await ProductVisualRender.standalone(sample, size: CGSize(width: 390, height: 200))
            let natural = try probes.rect("ref")
            for (scope, data) in [("self", stress), ("share", share)] {
                let name = "\(scope) \(size)"
                var script = try listScript()
                script.pages[scope] = .data(data)
                let (shown, image) = try await openList(
                    script, scope: scope, canvas: .init(width: 320, height: 1600, size: size),
                    waitFor: "order.card.STRESS.amount.right", images: []
                )
                let card = try rect("order.card.STRESS")
                try assertWholeAmount("order.card.STRESS.amount.right", inside: card, "\(name)：金额")
                XCTAssertNil(shown.probes["order.card.STRESS.amount.right.scroller.scrollHint"], "\(name)：金额不进横滑")

                // 缺标识时记一次失败，继续看其余字号与子 Tab
                guard let badge = shown.probes["order.card.STRESS.compareTag"]?.rect else {
                    XCTFail("\(name)：没有「比价订单」标识")
                    continue
                }
                assertInside(badge, card.insetBy(dx: CouliSpacing.s4, dy: 0), "\(name)：标识在卡片内边距以内")
                XCTAssertGreaterThanOrEqual(badge.width + 1, natural.width, "\(name)：标识没被挤窄")
                XCTAssertGreaterThanOrEqual(badge.height + 1, natural.height, "\(name)：标识没被压矮")
                for part in ["status.label", "number", "image", "title", "time", "amount.right.label", "amount.right"] {
                    assertDisjoint(badge, try rect("order.card.STRESS.\(part)"), "\(name)：标识与 \(part)")
                }
                let pixels = ProductVisualPixels(image)
                let surface = count(pixels, in: badge, near: .init(CouliColor.backgroundSurface, dark: false))
                let area = badge.width * badge.height * pixels.scale * pixels.scale
                XCTAssertGreaterThan(CGFloat(surface), area * 0.4, "\(name)：描边款，底色同卡片、不填色")
                let error = count(pixels, in: badge, near: .init(CouliColor.statusErrorText, dark: false))
                XCTAssertEqual(error, 0, "\(name)：中性标识，不用错误色")
            }
        }
    }
}

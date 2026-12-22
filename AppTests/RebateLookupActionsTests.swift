import Clipboard
@testable import Couli
import SwiftUI
import UIKit
import XCTest

/// 查返利半屏底栏的按钮层级（交付稿 rebateCheck / checkQuote4，第 4 批界面修复）：经真实入口打开半屏（`beginLookup`）、真实查询
/// （假 parse 服务，ClipboardWiringTests 同一套装配），再把生产 `RebateLookupView` 挂进窗口、按读屏树找按钮并激活。
/// - 只查出 1 件且未下架：多一个主按钮 `lookup.view`「查看商品与购买方式」，排在【重新查询】（`lookup.submit`，已降为次按钮）之前，
///   激活后进商品详情；
/// - 查出多件、或唯一一件已下架：没有 `lookup.view`，各卡自己进详情，底栏只剩【重新查询】。
extension ClipboardWiringTests {
    /// 与假 parse 服务的单卡同一份卡数据（`FakeParseApi` 的 card），`changes` 覆盖个别字段。
    private func lookupCard(_ changes: [String: Any] = [:]) -> [String: Any] {
        let card: [String: Any] = [
            "product_key": "tb:milk", "platform": "taobao", "item_ref": "ref-1", "link_id": "link-parse-1",
            "title": "t",
        ]
        return card.merging(changes) { $1 }
    }

    /// 首页根页打开查返利半屏，粘贴一段商品口令并真实查询一次（假服务回 1 张卡）。
    private func lookupAfterOneQuote() async throws -> (Fixture, RebateLookup) {
        let fixture = make()
        fixture.clipboard.sceneActive()
        fixture.clipboard.beginLookup()
        let draft = try XCTUnwrap(fixture.clipboard.lookup, "前提：首页根页能打开查返利半屏")
        fixture.api.reply = .success(card: true)
        draft.edit(link)
        fixture.clipboard.queryLookup(draft)
        await fixture.clipboard.waitForParse()
        XCTAssertEqual(fixture.api.bodies.count, 1, "前提：点查询后发出 1 次 parse")
        return (fixture, draft)
    }

    private func lookupCanvas(_ fixture: Fixture, _ draft: RebateLookup) async -> A11yCanvas {
        let canvas = A11yCanvas(AnyView(RebateLookupView(clipboard: fixture.clipboard, draft: draft)), height: 1400)
        _ = await canvas.wait(5) { nodes in nodes.contains { $0.id == "lookup.submit" } }
        return canvas
    }

    func testLookupSingleQuoteHasPrimaryViewButtonThatOpensDetail() async throws {
        try A11yTree.enable(self)
        let (fixture, draft) = try await lookupAfterOneQuote()
        XCTAssertEqual(draft.rows.count, 1, "前提：只查出 1 件")
        XCTAssertTrue(fixture.routing.router.path.isEmpty, "前提：查出结果时停在半屏，没有直接进详情")
        let canvas = await lookupCanvas(fixture, draft)
        defer { canvas.close() }
        let nodes = A11yTree.elements(canvas.root)
        let dump = A11yTree.dump(nodes)
        let view = try XCTUnwrap(nodes.first { $0.id == "lookup.view" }, "只查出 1 件：底栏要有主按钮 lookup.view：\n\(dump)")
        let submit = try XCTUnwrap(nodes.first { $0.id == "lookup.submit" }, "底栏仍有【重新查询】：\n\(dump)")
        XCTAssertTrue(view.isButton, "lookup.view 是按钮：\(view)")
        XCTAssertEqual(view.label, "查看商品与购买方式")
        XCTAssertLessThan(view.frame.minY, submit.frame.minY, "主按钮【查看商品与购买方式】排在次按钮【重新查询】之前")

        let before = fixture.routing.router.path.count
        XCTAssertTrue(A11yTree.activate(view), "lookup.view 的默认动作没有接住")
        await canvas.pump(0.6)
        XCTAssertEqual(fixture.routing.router.path.count, before + 1, "点【查看商品与购买方式】推入一页")
        XCTAssertEqual(fixture.routing.router.path.last?.route, "ProductDetail", "进的是这件商品的详情")
        XCTAssertTrue(draft.returningFromDetail, "从半屏打开的详情，返回时半屏还在")
    }

    func testLookupMultipleQuotesOrOffShelfHaveNoViewButton() async throws {
        try A11yTree.enable(self)
        let (fixture, draft) = try await lookupAfterOneQuote()
        XCTAssertEqual(draft.rows.count, 1, "前提：先查出 1 件")
        // 测试内直接换结果行（同一半屏、同一 revision）：两件都可买
        draft.rows = [
            ParseRow(card: lookupCard(), errorCode: nil, hitRaw: nil),
            ParseRow(card: lookupCard(["product_key": "tb:tea", "item_ref": "ref-2"]), errorCode: nil, hitRaw: nil),
        ]
        var canvas = await lookupCanvas(fixture, draft)
        var nodes = A11yTree.elements(canvas.root)
        // 读屏树只列叶子元素，卡片外层容器标识 lookup.result.N 不出现；改数卡片摘要节点
        XCTAssertEqual(nodes.filter { $0.id == "product.card.summary" }.count, 2,
                       "前提：两张结果卡都在：\n\(A11yTree.dump(nodes))")
        XCTAssertFalse(nodes.contains { $0.id == "lookup.view" }, "查出多件：底栏没有【查看商品与购买方式】：\n\(A11yTree.dump(nodes))")
        XCTAssertTrue(nodes.contains { $0.id == "lookup.submit" }, "底栏只剩【重新查询】")
        canvas.close()

        // 唯一一件已下架：也没有主按钮（下架卡不能进详情）
        draft.rows = [ParseRow(card: lookupCard(["availability": "off_shelf"]), errorCode: nil, hitRaw: nil)]
        canvas = await lookupCanvas(fixture, draft)
        defer { canvas.close() }
        nodes = A11yTree.elements(canvas.root)
        XCTAssertFalse(nodes.contains { $0.id == "lookup.view" }, "唯一一件已下架：没有【查看商品与购买方式】：\n\(A11yTree.dump(nodes))")
    }
}

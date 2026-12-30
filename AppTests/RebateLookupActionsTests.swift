import Clipboard
@testable import Couli
import ProductSearch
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

extension ClipboardWiringTests {
    private func keepClipboard(_ canvas: A11yCanvas, _ name: String) {
        let image = UIGraphicsImageRenderer(bounds: canvas.window.bounds).image { _ in
            canvas.window.drawHierarchy(in: canvas.window.bounds, afterScreenUpdates: true)
        }
        let shot = XCTAttachment(image: image)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func hit(_ raw: String, _ card: [String: Any]) -> [String: Any] {
        ["hit": ["platform": "taobao", "kind": "url", "raw": raw], "card": card]
    }

    private func parse(_ rows: [[String: Any]]) -> ParseAction {
        ParseResultAction.map(response: ["data": ["results": rows]], errorCode: nil, retryAfter: nil, traceId: nil)
    }

    func testUnpromotedPasteDoesNotOpenDetailOrShowOldPriceAndSearchIsExplicit() async throws {
        try A11yTree.enable(self)
        let app = make()
        let paste = app.clipboard
        paste.sceneActive()
        let raw = lookupCard(["rebate_basis": "no_rebate", "final_price_fen": 999, "title": "陶瓷杯"])
        paste.act(parse([hit(link, raw)]), origin: paste.currentOrigin())
        let result = try XCTUnwrap(paste.result)
        guard case let .cardList(rows, trace) = result.kind else { return XCTFail("not a lookup") }
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(app.routing.router.path.isEmpty)
        XCTAssertNil(rows.first?.card?["link_id"])
        XCTAssertNil(rows.first?.card?["final_price_fen"])
        XCTAssertNil(rows.first?.hitRaw)
        XCTAssertEqual(paste.products.stop(raw)?.reason, .noRebate)
        XCTAssertFalse(paste.openDetail(raw))
        let view = ClipboardCardList(clipboard: paste, id: result.id, rows: rows, traceId: trace)
        let canvas = A11yCanvas(AnyView(view), width: 320, size: .accessibility2)
        defer { canvas.close() }
        await canvas.pump()
        let nodes = A11yTree.elements(canvas.root)
        let labels = nodes.map(\.label)
        keepClipboard(canvas, "paste-unavailable")
        XCTAssertTrue(labels.contains("这件商品暂无返利"), labels.description)
        XCTAssertFalse(labels.contains("陶瓷杯"))
        XCTAssertFalse(nodes.contains { $0.id == "product.card.summary" })
        let button = try XCTUnwrap(nodes.first { $0.isButton && $0.label == "搜相似商品" })
        XCTAssertGreaterThanOrEqual(button.frame.height, 43.5)
        XCTAssertTrue(A11yTree.activate(button))
        await canvas.pump()
        let search = try XCTUnwrap(app.routing.router.path.last)
        XCTAssertEqual(search.route, "Search")
        XCTAssertEqual(search.params, ["q": .string("陶瓷杯"), "platform": .string("taobao")])
        XCTAssertNil(paste.result)
        XCTAssertTrue(app.api.bodies.isEmpty)
    }

    func testUnavailableWithinMixedPasteOnlyReplacesOneRowAndPreservesOtherLink() async throws {
        try A11yTree.enable(self)
        let app = make()
        let paste = app.clipboard
        paste.sceneActive()
        app.api.reply = .multi(errorCode: 30141)
        paste.pasted(entry: ManualPasteAction.entryHome, text: link)
        await paste.waitForParse()
        let result = try XCTUnwrap(paste.result)
        guard case let .cardList(rows, trace) = result.kind else { return XCTFail("not a lookup") }
        XCTAssertEqual(rows.count, 2)
        let first = try XCTUnwrap(paste.availableCard(rows[0]))
        let second = try XCTUnwrap(paste.productIssue(rows[1]))
        XCTAssertEqual(second.reason, .offShelf)
        XCTAssertNil(second.title)
        XCTAssertNil(second.prefill)
        XCTAssertEqual(second.search, ["platform": .string("taobao")])
        let canvas = A11yCanvas(AnyView(ClipboardCardList(clipboard: paste, id: result.id, rows: rows, traceId: trace)))
        defer { canvas.close() }
        await canvas.pump()
        keepClipboard(canvas, "paste-mixed")
        let nodes = A11yTree.elements(canvas.root)
        XCTAssertEqual(nodes.filter { $0.id == "product.card.summary" }.count, 1)
        XCTAssertTrue(nodes.contains { $0.label == "用商品名搜索" && $0.isButton })
        XCTAssertFalse(nodes.contains { $0.label.contains("https://") })
        XCTAssertEqual(first["product_key"] as? String, "tb:milk")
        let summary = try XCTUnwrap(nodes.first { $0.id == "product.card.summary" })
        XCTAssertTrue(summary.isButton)
        XCTAssertTrue(A11yTree.activate(summary))
        await canvas.pump()
        let detail = try XCTUnwrap(app.routing.router.path.last)
        XCTAssertEqual(detail.route, "ProductDetail")
        let seeds = paste.seeds
        XCTAssertNil(seeds.claim(UUID(), productKey: "tb:milk"))
        XCTAssertNil(seeds.claim(detail.id, productKey: "tb:milk", platform: "jd"))
        XCTAssertNil(seeds.claim(detail.id, productKey: "tb:other"))
        XCTAssertEqual(seeds.claim(detail.id, productKey: "tb:milk")?["link_id"] as? String, "link-parse-1")
        paste.sessionChanged()
        XCTAssertNil(seeds.claim(detail.id, productKey: "tb:milk"))
        paste.searchSimilar(result.id, row: 1)
        XCTAssertEqual(app.routing.router.path.count, 1)
    }

    func testUnavailableInlineKeepsOnlyLocallyExtractedTitleForManualSearch() async throws {
        let app = make()
        let paste = app.clipboard
        paste.sceneActive()
        app.api.reply = .inline(code: 30148)
        paste.pasted(entry: ManualPasteAction.entryHome, text: link)
        await paste.waitForParse()
        let result = try XCTUnwrap(paste.result)
        guard case let .cardList(rows, _) = result.kind else { return XCTFail("not a lookup") }
        let issue = try XCTUnwrap(paste.productIssue(rows[0]))
        XCTAssertNil(issue.title)
        XCTAssertEqual(issue.reason, .noRebate)
        XCTAssertEqual(issue.button, "clipboard.search_by_name")
        XCTAssertEqual(issue.prefill, "降噪蓝牙耳机")
        XCTAssertNil(rows[0].hitRaw)
        app.state.overlay = "auth_jump"
        paste.searchSimilar(result.id, row: 0)
        XCTAssertTrue(app.routing.router.path.isEmpty)
        app.state.overlay = nil
        paste.searchSimilar(result.id, row: 0)
        XCTAssertEqual(app.routing.router.path.last?.params, ["platform": .string("taobao"), "q": .string("降噪蓝牙耳机")])
        XCTAssertEqual(app.api.bodies.count, 1)
    }

    func testRecognitionFailureRemainsSeparateFromUnpromotedProduct() async {
        let app = make()
        app.clipboard.sceneActive()
        app.api.reply = .inline(code: 30132)
        app.clipboard.pasted(entry: ManualPasteAction.entryHome, text: link)
        await app.clipboard.waitForParse()
        guard case let .unrecognized(_, title) = app.clipboard.result?.kind else {
            return XCTFail("expected unrecognized")
        }
        XCTAssertEqual(title, "降噪蓝牙耳机")
        XCTAssertTrue(app.routing.router.path.isEmpty)
        XCTAssertNil(app.clipboard.products.stop(lookupCard()))
    }

    func testLookupStaleButtonCannotPurchaseOrNavigateAfterEditOrSharedStop() async throws {
        let (app, draft) = try await lookupAfterOneQuote()
        let paste = app.clipboard
        let revision = draft.revision
        let item = try XCTUnwrap(draft.rows.first?.card)
        let stop = try XCTUnwrap(ProductStop(item: item, reason: .offShelf, duringPurchase: true))
        paste.products.record(stop)
        XCTAssertNil(paste.availableCard(draft.rows[0]))
        paste.lookupDetail(draft, index: 0, revision: revision)
        XCTAssertTrue(app.routing.router.path.isEmpty)
        draft.edit("换了输入")
        paste.lookupSimilar(draft, index: 0, revision: revision)
        XCTAssertTrue(app.routing.router.path.isEmpty)
        XCTAssertTrue(paste.lookup === draft)
    }

    func testUnknownLinkIsNeverForwardedToSearchAndJDReasonIsPlatformSpecific() async throws {
        let app = make()
        let paste = app.clipboard
        paste.sceneActive()
        app.api.reply = .inline(code: 30132)
        paste.pasted(entry: ManualPasteAction.entryHome, text: "https://e.tb.cn/h.Demo01")
        await paste.waitForParse()
        XCTAssertEqual(app.api.bodies.count, 1)
        let result = try XCTUnwrap(paste.result)
        guard case let .unrecognized(_, title) = result.kind else { return XCTFail("expected unrecognized") }
        XCTAssertNil(title)
        paste.searchByName(result.id, prefill: title)
        XCTAssertEqual(app.routing.router.path.last?.params, [:])
        let row = ParseRow(card: nil, errorCode: 30121, hitRaw: nil, hitPlatform: "pdd")
        XCTAssertNil(paste.productIssue(row))
        XCTAssertNil(paste.resultRow(ParseAction(actionRaw: ParseResultAction.openDetail), title: nil))
    }

    func testProductTitleHintsNeverUseAnInputLinkOrPassword() {
        for raw in ["https://shop.invalid/path", "「https://shop.invalid/path」", "￥a88X6￥", "M88x8ee",
                    "123456", "a@b.test", "他的验证码 432100", "复制口令再下单", "www.example.test",
                    "优惠 e.tb.cn/H88", "点击ｈｔｔｐｓ：／／shop.invalid", "「０１２３４５」",
                    "邀请码 K7M2QX", "复制 htt\u{200B}ps://shop.invalid/path", "商品２１０２ ＠１２３"] {
            XCTAssertNil(ClipboardText.productTitleHint(raw), raw)
        }
        XCTAssertEqual(ClipboardText.productTitleHint("陶瓷水杯\nhttps://shop.invalid/path"), "陶瓷水杯")
        XCTAssertEqual(ClipboardText.productTitleHint("「Oats」 https://shop.invalid/path"), "Oats")
    }
}

extension ClipboardWiringTests {
    func testHomeLookupPasteOnlyFillsAndInviteRequiresConfirmation() throws {
        let rig = make()
        let app = rig.clipboard
        app.sceneActive()
        app.beginLookup()
        let draft = try XCTUnwrap(app.lookup)
        let deliver = try XCTUnwrap(app.beginPaste(entry: ManualPasteAction.entryHome))
        deliver("邀请码 K7M2QX")
        XCTAssertEqual(draft.input, "邀请码 K7M2QX")
        XCTAssertNil(app.result)
        XCTAssertTrue(app.inviteHistory.stamps().isEmpty)
        app.queryLookup(draft)
        XCTAssertNil(app.lookup)
        let prompt = try XCTUnwrap(app.result)
        guard case .inviteConfirm = prompt.kind else { return XCTFail("未提示确认") }
        XCTAssertNil(app.pendingInvite.peek())
        app.confirmInvite(prompt.id)
        XCTAssertEqual(app.pendingInvite.peek(), "K7M2QX")
        XCTAssertTrue(rig.routing.router.path.isEmpty)
        XCTAssertTrue(rig.api.bodies.isEmpty)
        app.beginLookup()
        let again = try XCTUnwrap(app.lookup)
        again.edit(draft.input)
        app.queryLookup(again)
        XCTAssertNil(app.result)
        XCTAssertFalse(again.searchByName)
        XCTAssertEqual(app.inviteHistory.stamps().count, 1)
        XCTAssertTrue(rig.api.bodies.isEmpty)
    }

    func testHomeLookupPrioritizesItemsAndDropsInvitesFromClosedEditors() async throws {
        let rig = make()
        let app = rig.clipboard
        app.sceneActive()
        app.beginLookup()
        let old = try XCTUnwrap(app.lookup)
        old.edit("邀请码 K7M2QX")
        app.closeLookup(old)
        app.beginLookup()
        let current = try XCTUnwrap(app.lookup)
        app.queryLookup(old)
        XCTAssertTrue(app.lookup === current)
        XCTAssertNil(app.result)
        current.edit("\(link) 邀请码 K7M2QX")
        app.queryLookup(current)
        await app.waitForParse()
        XCTAssertEqual(rig.api.bodies.count, 1)
        XCTAssertFalse(try XCTUnwrap(rig.api.bodies.first).contains("K7M2QX"))
        XCTAssertTrue(app.inviteHistory.stamps().isEmpty)
        XCTAssertNil(app.result)
    }
}

extension ClipboardWiringTests {
    func testMultiResultCaptionsNeverRepeatLinksTokensOrUnknownText() {
        func caption(_ value: String, platform: String? = nil) -> String? {
            ParseRow(card: nil, errorCode: 30132, hitRaw: value, hitPlatform: platform).sourceCaption
        }
        XCTAssertEqual(caption("https://u.jd.com/items?sample=example#end"), "u.jd.com/…")
        XCTAssertEqual(caption("￥AbCdEfGh12￥"), "淘宝")
        XCTAssertEqual(caption("unknown", platform: "pdd"), "拼多多")
        XCTAssertNil(caption("https://unrelated.invalid"))
        XCTAssertNil(caption("聊天文字 https://u.jd.com/demo"))
        XCTAssertNil(caption("邀请码 K7M2QX", platform: "not_a_platform"))
        XCTAssertNil(caption("https://account.taobao.com/session"))
    }
}

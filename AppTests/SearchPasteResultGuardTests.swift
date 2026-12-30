import Clipboard
@testable import Couli
import Foundation
import Router
import Search
import SwiftUI
import XCTest

@MainActor
private final class JDStatus: PurchaseStatusSource {
    var status = "on" {
        didSet { handlers.values.forEach { $0() } }
    }

    private var handlers: [UUID: @MainActor () -> Void] = [:]

    func purchaseStatus(platform: String) -> String? {
        platform == "jd" ? status : "on"
    }

    func observePurchaseStatus(_ handler: @escaping @MainActor () -> Void) -> SearchObservation {
        let id = UUID()
        handlers[id] = handler
        return SearchObservation { [weak self] in
            MainActor.assumeIsolated { self?.handlers[id] = nil }
        }
    }
}

extension SearchPasteGuardTests {
    /// 故意保留完整的商品键、报价和购买 CTA，不能因数据不足碰巧挡住详情。
    func jdRow(basis: String = "normal", availability: String = "ok", title: String? = "降噪耳机") -> [String: Any] {
        let rebate = basis == "no_rebate" ? 0 : 200
        var card: [String: Any] = [
            "platform": "jd", "product_key": "jd:12345678", "item_ref": "ref-jd-1",
            "title": title as Any? ?? NSNull(), "image": NSNull(), "source": "jd_union",
            "link_id": "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5a70",
            "price_fen": 3900, "coupon_fen": 0, "final_price_fen": 3900,
            "est_net_price_fen": 3900 - rebate, "rebate_min_fen": rebate, "rebate_max_fen": rebate,
            "rebate_basis": basis, "availability": availability, "benefit_tags": [String](),
            "cta": ["text_key": rebate == 0 ? "btn.buy.no_rebate" : "btn.buy.rebate"],
            "is_presale": false, "stale": false, "age_sec": 0, "quoted_at": "2026-12-20T10:00:00Z",
            "disclaimer_keys": ["price_basis.general", "rebate_estimate"],
        ]
        if rebate == 0 {
            card["est_net_price_fen"] = NSNull()
        }
        return ["hit": ["platform": "jd", "kind": "url", "raw": jdLink], "card": card]
    }

    /// 同时接受搜索框下的提示和查返利半屏。验收用户真正能读到、点到的动作。
    private func resultCanvas(_ fixture: PasteGuardPage) async throws -> A11yCanvas {
        let view: AnyView
        if let draft = fixture.clipboard.lookup {
            view = AnyView(RebateLookupView(clipboard: fixture.clipboard, draft: draft))
        } else {
            let result = try XCTUnwrap(fixture.clipboard.result, "应停在搜索页给出识别结果")
            if case let .cardList(rows, trace) = result.kind {
                view = AnyView(ClipboardCardList(
                    clipboard: fixture.clipboard,
                    id: result.id,
                    rows: rows,
                    traceId: trace
                ))
            } else {
                view = try XCTUnwrap(fixture.page.pasteResult)
            }
        }
        let canvas = A11yCanvas(view, width: 390, height: 1400)
        await canvas.pump()
        return canvas
    }

    private func assertNoOffer(
        _ nodes: [A11yNode], notice: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertFalse(notice.isEmpty, file: file, line: line)
        XCTAssertTrue(nodes.contains { $0.label.contains(notice) }, "缺少提示 \(notice)", file: file, line: line)
        XCTAssertFalse(nodes.contains {
            $0.id == "lookup.view" || $0.id == "product.card.summary" || ($0.isButton && $0.label.contains("购买"))
        }, "不可购买的结果不出卡，也不露出购买或查看商品的入口", file: file, line: line)
    }

    private func checkSearchRejection(_ row: [String: Any], key: String) async throws {
        try A11yTree.enable(self)
        let fixture = try makePage()
        try fixture.api.replyWithRows([row])
        try fixture.stage(jdLink)
        XCTAssertTrue(fixture.page.submitInput())
        await fixture.finish()
        try fixture.api.assertParse(jdLink)
        fixture.assertNoKeyword()
        XCTAssertNil(fixture.clipboard.seeds.claim(UUID(), productKey: "jd:12345678"))
        let canvas = try await resultCanvas(fixture)
        defer { canvas.close() }
        let nodes = A11yTree.elements(canvas.root)
        assertNoOffer(nodes, notice: ClipboardDraftTexts.text(key))
        let similar = try XCTUnwrap(nodes.first {
            $0.isButton && $0.label.contains(ClipboardDraftTexts.text("btn.search_similar"))
        })
        XCTAssertTrue(A11yTree.activate(similar))
        await canvas.pump(0.1)
        await fixture.finish()
        try fixture.api.assertSearch("降噪耳机", platform: "jd")
        XCTAssertEqual(fixture.routing.router.path.map(\.id), [fixture.id])
        XCTAssertEqual(fixture.page.history.keywords, ["降噪耳机"])
    }

    func testSingleNoRebateCardCannotSeedOrOpenDetailAndOffersSimilarOnJD() async throws {
        try await checkSearchRejection(jdRow(basis: "no_rebate"), key: "no_rebate.notice")
    }

    func testSingleOffShelfCardCannotSeedOrOpenDetailAndOffersSimilarOnJD() async throws {
        try await checkSearchRejection(jdRow(availability: "off_shelf"), key: "error.30141")
    }

    func testAvailableSingleCardStillOpensItsOwnDetailWithTheOriginalSeed() async throws {
        let fixture = try makePage()
        try fixture.api.replyWithRows([jdRow()])
        try fixture.stage(jdLink)
        XCTAssertTrue(fixture.page.submitInput())
        await fixture.finish()
        try fixture.api.assertParse(jdLink)
        XCTAssertEqual(fixture.routing.router.path.map(\.route), ["Search", "ProductDetail"])
        let detail = try XCTUnwrap(fixture.routing.router.path.last)
        XCTAssertEqual(detail.params["product_key"]?.stringValue, "jd:12345678")
        XCTAssertEqual(detail.params["platform"]?.stringValue, "jd")
        XCTAssertEqual(detail.params["item_ref"]?.stringValue, "ref-jd-1")
        let seed = try XCTUnwrap(fixture.clipboard.seeds.claim(detail.id, productKey: "jd:12345678"))
        XCTAssertEqual(seed["link_id"] as? String, "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5a70")
        XCTAssertTrue(fixture.page.history.keywords.isEmpty)
        XCTAssertEqual(fixture.page.state().input, "")
    }

    func testUnavailablePlatformShowsOnlyPlatformNoticeInsteadOfDetailOrBuying() async throws {
        try A11yTree.enable(self)
        let source = JDStatus()
        source.status = "not_launched"
        let fixture = try makePage(jdSearch: false, purchase: source)
        try fixture.api.replyWithRows([jdRow()])
        try fixture.stage(jdLink)
        XCTAssertTrue(fixture.page.submitInput())
        await fixture.finish()
        fixture.assertNoKeyword()
        let canvas = try await resultCanvas(fixture)
        defer { canvas.close() }
        let nodes = A11yTree.elements(canvas.root)
        let text = ClipboardDraftTexts.format("platform_no_rebate", ["platform_name": "京东"])
        assertNoOffer(nodes, notice: text)
        XCTAssertFalse(nodes.contains { $0.isButton && ($0.label.contains("商品名搜索") || $0.label.contains("搜相似")) })
    }

    func testLookupRejectsBlockedCardsInBothTheViewAndTheDetailAction() async throws {
        try A11yTree.enable(self)
        for (row, notice, stopAfterQuote) in [
            (jdRow(basis: "no_rebate"), ClipboardDraftTexts.text("no_rebate.notice"), false),
            (jdRow(availability: "off_shelf"), ClipboardDraftTexts.text("error.30141"), false),
            (jdRow(), ClipboardDraftTexts.format("platform_no_rebate", ["platform_name": "京东"]), true),
        ] {
            let source = JDStatus()
            let fixture = try makePage(purchase: source)
            fixture.clipboard.beginLookup()
            let draft = try XCTUnwrap(fixture.clipboard.lookup)
            draft.edit(jdLink)
            try fixture.api.replyWithRows([row])
            fixture.clipboard.queryLookup(draft)
            await fixture.finish()
            try fixture.api.assertParse(jdLink)
            let canvas = try await resultCanvas(fixture)
            defer { canvas.close() }
            let revision = draft.revision
            if stopAfterQuote {
                // 先出正常报价，点按前平台停用，旧点击回调也必须重新检查。
                XCTAssertTrue(A11yTree.elements(canvas.root).contains { $0.id == "lookup.view" })
                source.status = "not_launched"
                await canvas.pump()
            }
            assertNoOffer(A11yTree.elements(canvas.root), notice: notice)
            fixture.clipboard.lookupDetail(draft, index: 0, revision: revision)
            XCTAssertFalse(draft.returningFromDetail)
            fixture.assertNoKeyword()
        }
    }

    func testUnsupportedInlineAndWholeFailuresOfferSafeSearchWithoutSubmittingRawText() async throws {
        try A11yTree.enable(self)
        for inline in [true, false] {
            let fixture = try makePage()
            if inline {
                try fixture.api.replyWithRows([[
                    "hit": ["platform": "jd", "kind": "url", "raw": jdLink], "error_code": 30131,
                ]])
            } else {
                fixture.api.parseReply = PasteGuardAPI.failure(30131)
            }
            try fixture.stage(jdLink)
            XCTAssertTrue(fixture.page.submitInput())
            await fixture.finish()
            try fixture.api.assertParse(jdLink)
            try await tapNameWithoutTitle(fixture)
        }
    }

    func testWhole30131UsesOnlyLocalProductTitleAndWaitsForTheSearchByNameTap() async throws {
        try A11yTree.enable(self)
        let fixture = try makePage()
        fixture.api.parseReply = PasteGuardAPI.failure(30131)
        try fixture.stage("\(tbLink) 「全脂牛奶」 私人备注不要提交")
        XCTAssertTrue(fixture.page.submitInput())
        await fixture.finish()
        fixture.assertNoKeyword()
        XCTAssertEqual(fixture.api.calls.map(\.operationId), ["parseInput"])
        let body = try XCTUnwrap(fixture.api.calls.first?.body)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: String])
        let sent = try XCTUnwrap(object["text"])
        XCTAssertTrue([tbLink, "\(tbLink)\n全脂牛奶"].contains(sent))
        let canvas = try await resultCanvas(fixture)
        defer { canvas.close() }
        let nodes = A11yTree.elements(canvas.root)
        assertNoOffer(nodes, notice: ClipboardDraftTexts.text("error.30131"))
        let button = try XCTUnwrap(nodes.first { $0.isButton && $0.label.contains("商品名搜索") })
        XCTAssertTrue(A11yTree.activate(button))
        await canvas.pump(0.1)
        await fixture.finish()
        XCTAssertEqual(fixture.routing.router.path.map(\.id), [fixture.id])
        XCTAssertEqual(fixture.page.input, "全脂牛奶")
        XCTAssertEqual(fixture.api.calls.map(\.operationId), ["parseInput", "searchProducts"])
        try fixture.api.assertSearch("全脂牛奶", platform: "taobao")
    }

    func testUnavailableItemWithNoTitleCanOnlyReturnToAnEmptySearchField() async throws {
        try A11yTree.enable(self)
        let removed: [String: Any] = [
            "hit": ["platform": "jd", "kind": "url", "raw": jdLink], "error_code": 30141,
        ]
        for (row, key) in [(jdRow(basis: "no_rebate", title: nil), "no_rebate.notice"), (removed, "error.30141")] {
            let fixture = try makePage()
            try fixture.api.replyWithRows([row])
            try fixture.stage(jdLink)
            XCTAssertTrue(fixture.page.submitInput())
            await fixture.finish()
            try fixture.api.assertParse(jdLink)
            try await tapNameWithoutTitle(fixture, noticeKey: key)
        }
    }

    func testRecognitionDisabledLocallyShows30131WithNoUploadOrKeywordFallback() async throws {
        try A11yTree.enable(self)
        let config = #"{"features":{"flags":{"clipboard.enabled.jd":false,"clipboard.enabled.taobao":false}}}"#
        for raw in [jdLink, token] {
            let fixture = try makePage(config: config)
            try fixture.stage(raw)
            XCTAssertTrue(fixture.page.submitInput())
            await fixture.finish()
            XCTAssertEqual(fixture.clipboard.parseCount, 0)
            XCTAssertTrue(fixture.api.calls.isEmpty)
            try await tapNameWithoutTitle(fixture)
        }
    }

    func testUnrecognizedShareTextInSearchCannotSilentlySearchItsQuotedPrivateNote() async throws {
        try A11yTree.enable(self)
        let fixture = try makePage()
        try fixture.stage("复制这段话打开淘宝，淘口令已失效 「会议改到明天下午」")
        XCTAssertTrue(fixture.page.submitInput())
        await fixture.finish()
        XCTAssertTrue(fixture.api.calls.isEmpty, "没有有效链接或口令候选")
        try await tapNameWithoutTitle(fixture, noticeKey: "error.30132")
    }

    private func tapNameWithoutTitle(_ fixture: PasteGuardPage, noticeKey: String = "error.30131") async throws {
        fixture.assertNoKeyword()
        let canvas = try await resultCanvas(fixture)
        defer { canvas.close() }
        let nodes = A11yTree.elements(canvas.root)
        assertNoOffer(nodes, notice: ClipboardDraftTexts.text(noticeKey))
        let action = try XCTUnwrap(nodes.first {
            $0.isButton && $0.label.hasPrefix("用") && $0.label.contains("商品名搜索")
        })
        let before = fixture.api.calls
        XCTAssertTrue(A11yTree.activate(action))
        await canvas.pump(0.1)
        await fixture.finish()
        XCTAssertTrue(fixture.page.input.isEmpty)
        XCTAssertNil(fixture.clipboard.result)
        XCTAssertNil(fixture.clipboard.lookup)
        XCTAssertEqual(fixture.api.calls, before)
        fixture.assertNoKeyword()
    }
}

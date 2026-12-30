import Clipboard
@testable import Couli
import CouliNetwork
import Foundation
import Router
import Search
import SwiftUI
import UIKit
import XCTest

/// 从搜索框交付到请求边界，再检查用户能看到和改到的原文。两个端点都由 PasteGuardAPI 记录。
@MainActor
final class SearchPasteR2GuardTests: XCTestCase {
    private let jd = "https://item.jd.com/12345678.html"
    private let httpJD = "http://item.jd.com/12345678.html"
    private let taobao = "https://item.taobao.com/item.htm?id=87654321"
    private let unrelated = "https://item.jd.com.example.invalid/private?memo=only-local"
    private let jdDisabled = #"{"features":{"flags":{"clipboard.enabled.jd":false,"clipboard.enabled.taobao":true}}}"#

    private func makePage(config: String = "{}") throws -> PasteGuardPage {
        let suite = "SearchPasteR2GuardTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        // 京东关键词搜索仍开放，只关识别。
        return try PasteGuardPage(defaults: defaults, jdSearch: true, config: config, purchase: nil)
    }

    private func submit(_ raw: String, in fixture: PasteGuardPage) async throws {
        try fixture.stage(raw)
        XCTAssertTrue(fixture.page.submitInput())
        await fixture.finish()
        fixture.assertNoKeyword()
    }

    func testDisabledJDHTTPLinkNeverReachesParseOrKeywordSearch() async throws {
        try A11yTree.enable(self)
        let fixture = try makePage(config: jdDisabled)
        try await submit(httpJD, in: fixture)
        XCTAssertEqual(fixture.clipboard.parseCount, 0)
        XCTAssertTrue(fixture.api.calls.isEmpty)
        let canvas = A11yCanvas(AnyView(SearchView(config: fixture.page)))
        defer { canvas.close() }
        await canvas.pump()
        let nodes = A11yTree.elements(canvas.root)
        let notice = ClipboardDraftTexts.text("error.30131")
        XCTAssertFalse(notice.isEmpty)
        XCTAssertTrue(nodes.contains { $0.label.contains(notice) }, A11yTree.dump(nodes))
        let action = try XCTUnwrap(nodes.first {
            $0.isButton && $0.label.contains(ClipboardDraftTexts.text("clipboard.search_by_name"))
        })
        XCTAssertTrue(A11yTree.activate(action))
        await canvas.pump()
        await fixture.finish()
        XCTAssertEqual(fixture.page.input, "")
        XCTAssertTrue(fixture.api.calls.isEmpty)
        fixture.assertNoKeyword()
    }

    func testASCIICommaKeepsBothProductsAndEditingTheSecondSelectsOnlyItsURL() async throws {
        try A11yTree.enable(self)
        let fixture = try makePage()
        let raw = "🍎 \(jd),\(taobao)"
        // 服务器先答原文第二件。既核对实际请求，又验证按钮按命中原文定位，不能按返回顺序猜位置。
        try fixture.api.replyWithRows([
            ["hit": ["platform": "taobao", "kind": "url", "raw": taobao], "error_code": 30132],
            ["hit": ["platform": "jd", "kind": "url", "raw": jd], "error_code": 30131],
        ])
        try await submit(raw, in: fixture)
        try fixture.api.assertParse("\(jd)\n\(taobao)")
        let draft = try XCTUnwrap(fixture.clipboard.lookup, "两件商品应进入逐条核对")
        XCTAssertEqual(draft.input, raw)
        XCTAssertTrue(draft.localIssues.isEmpty, "分隔逗号不能成为第三条错误")
        XCTAssertEqual(draft.rows.count, 2)
        let index = try XCTUnwrap(draft.rows.firstIndex { $0.hitRaw == taobao })
        let view = RebateLookupView(clipboard: fixture.clipboard, draft: draft)
        let canvas = A11yCanvas(AnyView(view), height: 1400)
        defer { canvas.close() }
        await canvas.pump()
        let nodes = A11yTree.elements(canvas.root)
        let modify = try XCTUnwrap(nodes.first { $0.isButton && $0.id == "lookup.modify.\(index)" })
        XCTAssertEqual(modify.label, ClipboardDraftTexts.format("lookup.modify_item", ["number": "2"]))
        XCTAssertTrue(A11yTree.activate(modify))
        await canvas.pump()
        let editor = try XCTUnwrap(activeEditor(in: canvas.window))
        XCTAssertEqual(editor.selectedRange, (raw as NSString).range(of: taobao))
        editor.insertText("修正第二件")
        await canvas.pump()
        XCTAssertEqual(draft.input, "🍎 \(jd),修正第二件")
        XCTAssertTrue(draft.rows.isEmpty)
        try fixture.api.assertParse("\(jd)\n\(taobao)")
    }

    private func activeEditor(in view: UIView) -> UITextView? {
        if let editor = view as? UITextView, editor.isFirstResponder {
            return editor
        }
        for child in view.subviews {
            if let editor = activeEditor(in: child) {
                return editor
            }
        }
        return nil
    }

    private func submitWithOnlyTaobaoEnabled(_ raw: String) async throws -> PasteGuardPage {
        let fixture = try makePage(config: jdDisabled)
        var card = try ProductVisualCards.screenshotCard("tb_coupon_range")
        card["image"] = NSNull()
        card["rebate_basis"] = "normal"
        try fixture.api.replyWithRows([
            ["hit": ["platform": "taobao", "kind": "url", "raw": taobao], "card": card],
        ])
        try await submit(raw, in: fixture)
        try fixture.api.assertParse(taobao)
        return fixture
    }

    func testDisabledJDOnEitherSideOfCommaKeepsOnlyTaobaoInTheRequest() async throws {
        for raw in ["\(httpJD),\(taobao)", "\(taobao),\(httpJD)", "\(jd),\(taobao)", "\(taobao),\(jd)"] {
            let fixture = try await submitWithOnlyTaobaoEnabled(raw)
            let draft = try XCTUnwrap(fixture.clipboard.lookup, raw)
            XCTAssertEqual(draft.input, raw)
            XCTAssertEqual(draft.rows.compactMap(\.hitRaw), [taobao])
            XCTAssertEqual(draft.localIssues.count, 1, "只应有京东这一条本地拒绝")
            let blocked = try XCTUnwrap(draft.localIssues.first { $0.platform == "jd" }?.source)
            let original = raw.contains(httpJD) ? httpJD : jd
            XCTAssertEqual(blocked.range, (raw as NSString).range(of: original))
        }
    }

    func testMixedBatchKeepsDisabledJDLocalAndTheSecondTaobaoCardOpensItsOwnDetail() async throws {
        try A11yTree.enable(self)
        let raw = "\(httpJD),\(taobao)\n\(unrelated)"
        let fixture = try await submitWithOnlyTaobaoEnabled(raw)
        let draft = try XCTUnwrap(fixture.clipboard.lookup)
        XCTAssertEqual(draft.input, raw)
        let canvas = A11yCanvas(AnyView(RebateLookupView(clipboard: fixture.clipboard, draft: draft)), height: 1600)
        defer { canvas.close() }
        await canvas.pump()
        let nodes = A11yTree.elements(canvas.root)
        let reason = ClipboardDraftTexts.text("error.30131")
        XCTAssertTrue(nodes.contains { $0.label.contains(reason) }, A11yTree.dump(nodes))
        let summaries = nodes.filter { $0.isButton && $0.id == "product.card.summary" }
        XCTAssertEqual(summaries.count, 1, A11yTree.dump(nodes))
        let summary = try XCTUnwrap(summaries.first)
        XCTAssertTrue(A11yTree.activate(summary))
        await canvas.pump()
        let destination = try XCTUnwrap(fixture.routing.router.path.last)
        XCTAssertEqual(destination.route, "ProductDetail")
        XCTAssertEqual(destination.params["platform"]?.stringValue, "taobao")
        XCTAssertEqual(destination.params["product_key"]?.stringValue, "tb:visual-milk")
        try fixture.api.assertParse(taobao)
    }

    func testUnrelatedDomainCannotRideAlongWithEitherProduct() async throws {
        for raw in ["\(jd),\(taobao),\(unrelated)", "\(jd),\(unrelated),\(taobao)",
                    "\(unrelated)\n\(jd)\n\(taobao)"] {
            let fixture = try makePage()
            try await submit(raw, in: fixture)
            try fixture.api.assertParse("\(jd)\n\(taobao)")
            XCTAssertEqual(fixture.clipboard.lookup?.input, raw)
        }
    }

    func testUnrelatedDomainAloneIsNeitherParsedNorSearched() async throws {
        let fixture = try makePage()
        try await submit(unrelated, in: fixture)
        XCTAssertTrue(fixture.api.calls.isEmpty)
        XCTAssertEqual(fixture.clipboard.parseCount, 0)
    }

    func testKeywordSubmissionRetiresFailedLinkRetryWhileLoadingAndAfterSuccess() async throws {
        try A11yTree.enable(self)
        let fixture = try makePage()
        fixture.api.parseReply = .transportFailure(
            kind: "timeout", httpStatus: nil, idempotencyKey: nil, pendingKeyUnknown: false
        )
        try await submit(jd, in: fixture)
        try fixture.api.assertParse(jd)
        let failed = try XCTUnwrap(fixture.clipboard.result)
        guard case .networkFailed = failed.kind else { return XCTFail("前提是 A 超时并允许重试") }
        let canvas = A11yCanvas(AnyView(SearchView(config: fixture.page)), height: 1200)
        defer { canvas.close() }
        await canvas.pump()
        let retry = ClipboardDraftTexts.text("clipboard.retry")
        XCTAssertTrue(A11yTree.elements(canvas.root).contains { $0.isButton && $0.label == retry })

        fixture.api.holdNextSearch = true
        defer { fixture.api.release() }
        fixture.page.input = "牛奶"
        await canvas.pump()
        let submit = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.id == "search.submit" })
        XCTAssertTrue(A11yTree.activate(submit))
        await waitUntil("没有收到普通关键词 B") { fixture.api.held != nil }
        XCTAssertEqual(fixture.page.controller.snapshot.phase, .loading)
        await assertRetired(failed.id, in: fixture, canvas: canvas)
        fixture.api.release()
        await fixture.finish()
        XCTAssertEqual(fixture.page.controller.snapshot.phase, .empty)
        await assertRetired(failed.id, in: fixture, canvas: canvas)
        try fixture.api.assertSearch("牛奶", platform: "taobao", after: 1)
        XCTAssertEqual(fixture.page.history.keywords, ["牛奶"])
        XCTAssertEqual(fixture.page.state().conditions.keyword, "牛奶")
        XCTAssertEqual(fixture.routing.router.path.map(\.id), [fixture.id])
    }

    func testWhenKeywordAlsoFailsItsOnlyRetryRepeatsTheKeywordRequest() async throws {
        try A11yTree.enable(self)
        let fixture = try makePage()
        fixture.api.parseReply = .transportFailure(
            kind: "disconnect", httpStatus: nil, idempotencyKey: nil, pendingKeyUnknown: false
        )
        try await submit(jd, in: fixture)
        try fixture.api.assertParse(jd)
        let failed = try XCTUnwrap(fixture.clipboard.result)
        guard case .networkFailed = failed.kind else { return XCTFail("前提是 A 断网并允许重试") }
        let success = fixture.api.searchReply
        fixture.api.searchReply = PasteGuardAPI.failure(50001)
        fixture.page.input = "牛奶"
        XCTAssertTrue(fixture.page.submitInput())
        await fixture.finish()
        XCTAssertEqual(fixture.page.controller.snapshot.phase, .error)
        try fixture.api.assertSearch("牛奶", platform: "taobao", after: 1)
        let keywordCall = try XCTUnwrap(fixture.api.calls.last)
        let canvas = A11yCanvas(AnyView(SearchView(config: fixture.page)), height: 1200)
        defer { canvas.close() }
        await canvas.pump()
        let retry = ClipboardDraftTexts.text("clipboard.retry")
        let buttons = A11yTree.elements(canvas.root).filter { $0.isButton && $0.label == retry }
        XCTAssertEqual(buttons.count, 1, "只应留下 B 的重试")
        fixture.api.searchReply = success
        let button = try XCTUnwrap(buttons.first)
        XCTAssertTrue(A11yTree.activate(button))
        await canvas.pump(0.1)
        await fixture.finish()
        XCTAssertEqual(fixture.page.controller.snapshot.phase, .empty)
        XCTAssertEqual(Array(fixture.api.calls.dropFirst()), [keywordCall, keywordCall])
        XCTAssertEqual(fixture.clipboard.parseCount, 1)
        XCTAssertEqual(fixture.page.history.keywords, ["牛奶"])
    }

    private func assertRetired(_ id: Int64, in fixture: PasteGuardPage, canvas: A11yCanvas,
                               file: StaticString = #filePath, line: UInt = #line) async {
        await canvas.pump(0.1)
        let retry = ClipboardDraftTexts.text("clipboard.retry")
        XCTAssertFalse(A11yTree.elements(canvas.root).contains {
            $0.id == "clipboard.retry" || ($0.isButton && $0.label == retry)
        }, "B 已经提交，页面仍在显示 A 的重试", file: file, line: line)
        // 即使旧按钮在视图更新前排队，它捕获的原结果编号也必须失效。
        fixture.clipboard.retryParse(id)
        await fixture.clipboard.waitForParse()
        XCTAssertEqual(fixture.clipboard.parseCount, 1, file: file, line: line)
        XCTAssertEqual(fixture.clipboard.readCount, 1, file: file, line: line)
        XCTAssertEqual(fixture.api.calls.map(\.operationId), ["parseInput", "searchProducts"], file: file, line: line)
    }
}

import Clipboard
@testable import Couli
import Foundation
import Router
import Search
import XCTest

/// app-search §1、§2、§6，BR-ID-16。只以明确的搜索手势区分填框和查返利。
@MainActor
final class SearchPasteGuardTests: XCTestCase {
    let token = "￥AbCdEf12￥"
    let jdLink = "https://item.jd.com/12345678.html"
    let tbLink = "https://e.tb.cn/h.Demo01"

    func makePage(
        jdSearch: Bool = true, config: String = "{}", purchase: PurchaseStatusSource? = nil
    ) throws -> PasteGuardPage {
        let suite = "SearchPasteGuardTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return try PasteGuardPage(defaults: defaults, jdSearch: jdSearch, config: config, purchase: purchase)
    }

    func testMixedTokenAndJDLinkKeepBothCandidatesButNeverUploadAdjacentTitles() async throws {
        for (raw, expected) in [
            ("\(token) 「仅属于口令的标题」\n\(jdLink)", "\(token)\n\(jdLink)"),
            ("「淘宝私有标题」 \(token)\r\n\(jdLink) 「京东私有标题」", "\(token)\n\(jdLink)"),
            ("\(jdLink) 「京东私有标题」；\(token) 「淘宝私有标题」", "\(jdLink)\n\(token)"),
        ] {
            let fixture = try makePage()
            // 即使服务端只找回一张可买的卡，原来也是两件，仍要保留原文逐条纠错。
            try fixture.api.replyWithRows([jdRow()])
            try fixture.stage(raw)
            XCTAssertTrue(fixture.page.submitInput())
            await fixture.finish()
            XCTAssertEqual(fixture.clipboard.lookup?.input, raw)
            fixture.assertNoKeyword()
            try fixture.api.assertParse(expected)
        }
    }

    func testJDHitWithoutTitleCannotBorrowTheOnlyQuotedTitleFromANeighboringToken() async throws {
        let fixture = try makePage()
        try fixture.api.replyWithRows([[
            "hit": ["platform": "jd", "kind": "url", "raw": jdLink], "error_code": 30131,
        ]])
        let raw = "🍎 \(token) 「苹果」\r\n\(jdLink)"
        try fixture.stage(raw)
        XCTAssertTrue(fixture.page.submitInput())
        await fixture.finish()
        try fixture.api.assertParse("\(token)\n\(jdLink)")
        let draft = try XCTUnwrap(fixture.clipboard.lookup)
        XCTAssertEqual(draft.input, raw)
        let rowIssue = draft.rows.firstIndex { $0.hitRaw == jdLink }.map { index in
            draft.issue(for: draft.rows[index], id: String(index))
        }
        let issue = try XCTUnwrap(draft.singleIssue ?? rowIssue)
        let source = try XCTUnwrap(issue.source)
        XCTAssertEqual(source.range, (raw as NSString).range(of: jdLink))
        XCTAssertNil(source.title(in: raw))
        fixture.clipboard.lookupSearch(draft, issue: issue)
        await fixture.finish()
        XCTAssertNil(fixture.clipboard.lookup)
        XCTAssertTrue(fixture.page.input.isEmpty)
        fixture.assertNoKeyword()
        try fixture.api.assertParse("\(token)\n\(jdLink)")
    }

    func testPureTokenAndDecoratedTokenSendOnlyTheExactCandidateAfterConfirmation() async throws {
        // open-trade-vectors 和锁定的 OpenAPI 分享示例。G03 未规定自动探测纯口令，这里只测主动搜索。
        let maximum = "¥A" + String(repeating: "9", count: 31) + "¥"
        for (raw, expected) in [
            (token, token),
            ("私人备注 复制 ₤AbCd1234₤ 打开淘宝 尾注勿传", "₤AbCd1234₤"),
            ("前缀 ￥Ab1Cd2￥ 私人后缀", "￥Ab1Cd2￥"),
            ("前缀 \(maximum) 私人后缀", maximum),
        ] {
            let fixture = try makePage()
            try fixture.stage(raw)
            XCTAssertTrue(fixture.page.submitInput())
            await fixture.finish()
            fixture.assertNoKeyword()
            try fixture.api.assertParse(expected)
        }
    }

    func testKeyboardPastedContractTokenDoesNotBecomeAKeywordOrRestorationInput() async throws {
        let fixture = try makePage()
        let raw = "₤AbCd1234₤"
        var saved: [SearchPageState] = []
        fixture.page.onStateChange = { saved.append($0) }
        fixture.page.input = raw
        fixture.page.flushState()
        fixture.assertNoKeyword()
        XCTAssertTrue(fixture.page.submitInput())
        await fixture.finish()
        fixture.page.flushState()
        XCTAssertFalse(saved.contains { !$0.input.isEmpty || !$0.conditions.keyword.isEmpty })
        XCTAssertEqual(fixture.clipboard.readCount, 0)
        fixture.assertNoKeyword()
        try fixture.api.assertParse(raw)
    }

    func testLookupRejectsNonTokensAndDoesNotSplitATokenInsideAURL() async throws {
        // 与服务端候选规则对齐。纯数字、过短、超长、非字母数字都不能扩大上传范围。
        let fixture = try makePage()
        fixture.clipboard.beginLookup()
        let draft = try XCTUnwrap(fixture.clipboard.lookup)
        for raw in ["￥1234567890￥", "￥a12B3￥", "￥a-b34567￥", "￥凑狸牛奶示例￥",
                    "￥" + String(repeating: "a", count: 33) + "￥"] {
            draft.edit("本机备注 \(raw) 只留在设备")
            fixture.clipboard.queryLookup(draft)
            await fixture.finish()
            XCTAssertTrue(fixture.api.calls.isEmpty, raw)
            XCTAssertTrue(draft.rows.isEmpty)
        }
        let nested = jdLink + "?ref=$AbCd1234$"
        draft.edit("本地备注 \(nested) 尾注")
        fixture.clipboard.queryLookup(draft)
        await fixture.finish()
        try fixture.api.assertParse(nested)
        fixture.assertNoKeyword()
    }

    func testMixedCandidateLimitIsCheckedBeforeAnyPartialUpload() async throws {
        let fixture = try makePage()
        let raw = [token, jdLink, tbLink, "https://u.jd.com/Other02"].joined(separator: "\n")
        try fixture.stage(raw)
        XCTAssertTrue(fixture.page.submitInput())
        await fixture.finish()
        XCTAssertTrue(fixture.api.calls.isEmpty, "口令和链接共同占用三条上限，不截断或拆请求")
        let draft = try XCTUnwrap(fixture.clipboard.lookup)
        XCTAssertEqual(draft.input, raw)
        XCTAssertFalse(draft.notice?.isEmpty ?? true)
        XCTAssertTrue(draft.rows.isEmpty)
        fixture.assertNoKeyword()
    }

    func testConfirmedKeywordPasteOrFullReplacementOfLinkUsesOnlySearchProducts() async throws {
        for raw in ["牛奶", "\(tbLink) 「原商品」 私人备注"] {
            let fixture = try makePage()
            try fixture.stage(raw)
            if raw != "牛奶" {
                // 全选覆盖，一次变更直接从链接变为关键词，期间没有空字符串。
                fixture.page.input = "牛奶"
            }
            await settle()
            await fixture.finish()
            XCTAssertTrue(fixture.api.calls.isEmpty)
            XCTAssertTrue(fixture.page.history.keywords.isEmpty)
            XCTAssertTrue(fixture.page.submitInput())
            await fixture.finish()
            XCTAssertEqual(fixture.api.calls.map(\.operationId), ["searchProducts"])
            XCTAssertEqual(fixture.page.history.keywords, ["牛奶"])
            XCTAssertEqual(fixture.page.state().conditions.keyword, "牛奶")
            XCTAssertNil(fixture.clipboard.result)
            XCTAssertNil(fixture.clipboard.lookup)
            XCTAssertEqual(fixture.clipboard.readCount, 1)
            try fixture.api.assertSearch("牛奶", platform: "taobao")
        }
    }

    func testSessionChangeBetweenKeywordPasteAndConfirmationRejectsOriginalAndOverwrittenDraft() async throws {
        for raw in ["牛奶", tbLink] {
            let fixture = try makePage()
            try fixture.stage(raw)
            fixture.page.input = "牛奶"
            fixture.clipboard.sessionChanged()
            XCTAssertFalse(fixture.page.submitInput())
            await fixture.finish()
            XCTAssertEqual(fixture.page.input, "")
            XCTAssertTrue(fixture.api.calls.isEmpty)
            fixture.assertNoKeyword()
        }
    }

    func testLocalLookupFailureNeverSubmitsUnrecognizedClipboardTextAsAProductTitle() async throws {
        for raw in ["会议改到明天下午", "「只在本机的私人笔记」"] {
            let fixture = try makePage()
            fixture.clipboard.beginLookup()
            let draft = try XCTUnwrap(fixture.clipboard.lookup)
            let paste = try XCTUnwrap(fixture.clipboard.beginPaste(entry: ManualPasteAction.entrySearchTyping))
            paste(raw)
            XCTAssertEqual(draft.input, raw)
            fixture.clipboard.queryLookup(draft)
            await fixture.finish()
            XCTAssertTrue(fixture.api.calls.isEmpty)
            let issue = try XCTUnwrap(draft.singleIssue, "本机无候选时，用户仍可改用商品名搜索")
            fixture.clipboard.lookupSearch(draft, issue: issue)
            await settle()
            await fixture.finish()
            XCTAssertNil(fixture.clipboard.lookup)
            XCTAssertTrue(fixture.page.input.isEmpty)
            XCTAssertTrue(fixture.api.calls.isEmpty, "用户还没有输入商品名，不能用剪贴板正文自动搜索")
            fixture.assertNoKeyword()
        }
    }
}

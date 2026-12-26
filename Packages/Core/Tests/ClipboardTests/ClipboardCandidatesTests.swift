@testable import Clipboard
import Foundation
import XCTest

final class ClipboardCandidatesTests: XCTestCase {
    typealias Row = SharedClipboard.Row

    private func rows(_ key: String, count: Int, _ run: (Row, Row, String) throws -> Void) throws {
        let root = try SharedClipboard.load("clipboard-candidates")
        let cases = try XCTUnwrap(root[key] as? [Row])
        XCTAssertEqual(cases.count, count)
        for row in cases {
            try run(row, XCTUnwrap(row["expect"] as? Row), XCTUnwrap(row["name"] as? String))
        }
    }

    private func rules(_ row: Row) -> ClipboardRules {
        let limits = row["tighten"] as? Row
        var result = ClipboardRules.defaults
        result.limits = ClipboardLimits(platforms: limits?["platforms"] as? [String],
                                        removeHosts: limits?["removeHosts"] as? [String] ?? [],
                                        tpwdEnabled: limits?["tpwdEnabled"] as? Bool ?? true)
        return result
    }

    func testHostsAndProviderSwitches() throws {
        try rows("hostCheck", count: 51) { row, expected, name in
            let url = try XCTUnwrap(row["url"] as? String)
            let result = ClipboardHostCheck.check(url, limits: rules(row).limits)
            XCTAssertEqual(result.allowed, expected["allowed"] as? Bool, name)
            XCTAssertEqual(result.platform, expected["platform"] as? String, name)
            if let reason = expected["reasonRaw"] as? String {
                XCTAssertEqual(result.reasonRaw, reason, name)
            }
        }
        try rows("flagLimits", count: 9) { row, expected, name in
            let limits = try ClipboardLimits.fromFeatures(["flags": XCTUnwrap(row["flags"] as? Row)])
            if expected["platforms"] is NSNull {
                XCTAssertNil(limits.platforms, name)
            } else {
                XCTAssertEqual(limits.platforms, try Set(XCTUnwrap(expected["platforms"] as? [String])), name)
            }
        }
    }

    func testBothTokenFormatsAndCandidateOrder() throws {
        try rows("tpwdExtract", count: 29) { row, expected, name in
            let text = try XCTUnwrap(row["text"] as? String)
            let matches = ClipboardCandidate.tokenSpans(text, limits: rules(row).limits)
            XCTAssertEqual(matches.map(\.1), expected["tokens"] as? [String], name)
        }
        try rows("candidates", count: 11) { row, expected, name in
            let text = try XCTUnwrap(row["text"] as? String)
            let items = ClipboardCandidate.extract(text, rules: rules(row),
                                                   shareDomains: row["shareDomains"] as? [String] ?? [])
            let result = items.map { ["kindRaw": $0.kindRaw, "platform": $0.platform, "raw": $0.raw] }
            XCTAssertEqual(result, expected["items"] as? [[String: String]], name)
            let upload = ClipboardText.uploadText(links: items.map(\.raw), text: text, maxLinks: items.count)
            XCTAssertEqual(upload.isEmpty ? nil : upload, expected["uploadText"] as? String, name)
        }
    }

    func testDisplayNeverExposesLinkPathOrToken() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 {
            url.deleteLastPathComponent()
        }
        url.appendPathComponent("contracts/snapshot/contracts/texts.default.json")
        let data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Row)
        let labels = try XCTUnwrap(data["texts"] as? Row)
        try rows("promptDisplay", count: 10) { row, expected, name in
            let text = try XCTUnwrap(row["text"] as? String)
            let items = ClipboardCandidate.extract(text, rules: rules(row), shareDomains: [])
            let first = try XCTUnwrap(items.first)
            XCTAssertEqual(first.platform, expected["platform"] as? String, name)
            XCTAssertEqual(first.labelRaw, expected["labelRaw"] as? String, name)
            XCTAssertEqual(first.display, expected["display"] as? String, name)
            XCTAssertEqual(labels[first.displayKey] as? String, expected["displayName"] as? String, name)
            XCTAssertEqual(items.count, expected["count"] as? Int, name)
        }
    }

    func testCandidateFiltersApplyToClassificationAndManualPaste() throws {
        try rows("classify", count: 6) { row, expected, name in
            let state = try XCTUnwrap(row["context"] as? Row)
            let text = try XCTUnwrap(row["text"] as? String)
            let context = try ClipboardContext(
                selfWritten: XCTUnwrap(state["selfWritten"] as? [String]), prompted: [],
                inviteEligible: XCTUnwrap(state["inviteEligible"] as? Bool), selfInviteCode: nil,
                shareDomains: XCTUnwrap(state["shareDomains"] as? [String])
            )
            let result = ClipboardClassifier.classify(text: text, context: context, rules: rules(row), nowMs: 0)
            XCTAssertEqual(result.kindRaw, expected["kindRaw"] as? String, name)
            XCTAssertEqual(result.reasonRaw, expected["reasonRaw"] as? String, name)
            XCTAssertEqual(result.uploadText, expected["uploadText"] as? String, name)
        }
        try rows("manualPaste", count: 8) { row, expected, name in
            let result = try ManualPasteAction.decide(
                entry: XCTUnwrap(row["entry"] as? String), text: XCTUnwrap(row["text"] as? String), rules: rules(row)
            )
            XCTAssertEqual(result.actionRaw, expected["actionRaw"] as? String, name)
            XCTAssertEqual(result.uploadText, expected["uploadText"] as? String, name)
        }
    }

    func testKeepAccountLinksAndSensitiveQuotedTextOutOfRequest() {
        let safe = "https://u.jd.com/demo"
        for secret in ["13800138000", "验证码 482731", "https://other.example", "邀请码 K7M2QX", "name@example.com",
                       "€ABC€", "装饰\u{200B}文字", "前缀123456后缀"] {
            let text = "聊天内容 \(safe) 「\(secret)」"
            let result = ManualPasteAction.decide(entry: "home", text: text, rules: .defaults)
            XCTAssertEqual(result.uploadText, safe)
        }
        let token = "€AbCdEfGh12€"
        let quotedToken = ManualPasteAction.decide(entry: "home", text: "\(safe) 「\(token)」", rules: .defaults)
        XCTAssertEqual(quotedToken.uploadText, "\(safe)\n\(token)", "合法口令只出现一次，不再作为标题附加")
        for url in ["https://login.taobao.com/page", "https://passport.jd.com",
                    "https://u.jd.com/page?access_token=sample", "https://m.tb.cn/item#sms_code=123456"] {
            XCTAssertNil(ManualPasteAction.decide(entry: "home", text: url, rules: .defaults).uploadText)
        }
    }
}

extension ClipboardCandidatesTests {
    func testTitlesDoNotIncludeFormattedPhoneNumbersOrSensitiveFields() {
        let safe = "https://u.jd.com/demo"
        let sensitive = [
            "姓名１３８００１３８０００短信", "号码 138 0013 8000", "区号 010-5555-5555",
            "尾号 １２３‑４５６", "动态码 1234", "收件人 小明", "密码 Qw789", "提取码 ABCX",
            "支付 ١٢٣٤٥٦", "路径 /ＣＺ１２３４", "提示 123\u{200B}456",
        ]
        for title in sensitive {
            let text = "\(safe) 「\(title)」"
            XCTAssertEqual(ClipboardText.uploadText(links: [safe], text: text, maxLinks: 1), safe)
            XCTAssertNil(ClipboardText.productTitleHint(text))
        }
        let title = "儿童牛奶 250ml × 24盒"
        XCTAssertEqual(ClipboardText.uploadText(links: [safe], text: "\(safe) 「\(title)」", maxLinks: 1),
                       "\(safe)\n\(title)")
    }

    func testNestedAccountLinksAndOversizedInputDoNotProduceCandidates() {
        for url in [
            "https://m.jd.com/item?url=https%3A%2F%2Ftest.invalid%2F%3Fauth_code%3Dexample",
            "https://u.jd.com/item?mobile=example",
            "https://e.tb.cn/item#form?session_id=example",
        ] {
            XCTAssertTrue(ClipboardCandidate.extract(url, rules: .defaults, shareDomains: []).isEmpty)
        }
        let oversized = "https://u.jd.com/demo 邀请码 K7M2QX" + String(repeating: "a", count: 20000)
        let decision = ManualPasteAction.decide(entry: "home", text: oversized, rules: .defaults)
        XCTAssertNil(decision.uploadText)
        XCTAssertNil(decision.prefill)
        XCTAssertNil(decision.code)
        XCTAssertTrue(ClipboardCandidate.extract(oversized, rules: .defaults, shareDomains: []).isEmpty)
        XCTAssertNil(ClipboardText.productTitleHint(oversized))
    }
}

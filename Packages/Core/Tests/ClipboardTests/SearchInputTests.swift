import Clipboard
import XCTest

final class SearchInputTests: XCTestCase {
    private let first = "https://e.tb.cn/h.Demo01"
    private let second = "https://item.jd.com/123.html"
    private let token = "￥ABCD12345￥"

    func testRevalidationRequiresEveryCandidateAndOnlyOneOptionalSafeTitle() {
        var jdOnly = ClipboardRules.defaults
        jdOnly.limits = ClipboardLimits(platforms: ["jd"])
        let title = "\n儿童保温杯"
        for original in [first, token, token + title, first + "\n" + second, second + "\n" + first + title] {
            XCTAssertTrue(ClipboardCandidate.allowsUpload(original, rules: .defaults, shareDomains: []))
            XCTAssertFalse(ClipboardCandidate.allowsUpload(original, rules: jdOnly, shareDomains: []))
        }
        XCTAssertTrue(ClipboardCandidate.allowsUpload(second + title, rules: jdOnly, shareDomains: []))
        for invalid in ["", "商品名", "前言\n" + first, second + title + title, first + "\n验证码 123456",
                        first + "\nhttps://invalid.test/1", first + " " + second, token + "\n"] {
            XCTAssertFalse(ClipboardCandidate.allowsUpload(invalid, rules: .defaults, shareDomains: []))
        }
    }

    func testAcceptsOrdinaryProductNamesAndModels() {
        for word in ["milk tea", "  保温杯 500ml  ", "WH-1000XM5", "Kindle 6.8 英寸", "防盗密码锁", "水杯", "奶粉2段"] {
            XCTAssertTrue(SearchInput.isKeyword(word))
            XCTAssertEqual(SearchInput.resolve(word, rules: .defaults, shareDomains: []), .keyword)
        }
    }

    func testProductSubmissionStripsUnrelatedTextAndDeduplicatesWithoutChangingOrder() {
        let text = "手机号 13800000000 「全脂牛奶」 " + [second, first, second].joined(separator: "\n")
        XCTAssertEqual(SearchInput.resolve(text, rules: .defaults, shareDomains: []),
                       .product(upload: second + "\n" + first, title: "全脂牛奶"))
        XCTAssertEqual(
            SearchInput.resolve(token, rules: .defaults, shareDomains: []),
            .product(upload: token, title: nil)
        )
        XCTAssertEqual(SearchInput.resolve("「手机 13800000000」 " + first, rules: .defaults, shareDomains: []),
                       .product(upload: first, title: nil))
    }

    // #24 test-change X-74：标题只作本机的搜索提示，不再混入链接请求。
    func testMaterialIncludesOnlySupportedLinksAndNeverBecomesAnInvitationOrQuery() {
        let material = "【线报】「全脂牛奶」 明天收货 邀请码 K7M2QX " + token + " https://invalid.test/demo "
        let valid = material + second + " " + first + " " + second
        XCTAssertEqual(SearchInput.resolve(valid, rules: .defaults, shareDomains: []),
                       .product(upload: second + "\n" + first, title: "全脂牛奶"))
        for text in [material, "线报素材 仅此一句", "线报：收件人 小明", "【线报】" + token] {
            XCTAssertFalse(SearchInput.isKeyword(text))
            XCTAssertEqual(SearchInput.resolve(text, rules: .defaults, shareDomains: []), .unrecognized)
        }
        let grouped = "购物群\n今日线报：仅限好友 " + first
        XCTAssertNil(SearchInput.titleHint(grouped))
        XCTAssertNil(SearchInput.titleHint("【线报】「【线报】同款」 " + first))
        XCTAssertEqual(SearchInput.resolve(grouped, rules: .defaults, shareDomains: []),
                       .product(upload: first, title: nil))
        XCTAssertEqual(SearchInput.resolve("普通面料素材", rules: .defaults, shareDomains: []), .keyword)
    }

    func testInviteTextAndApprovedLandingRequireExplicitConfirmation() {
        for text in ["邀请码 Ｋ７ｍ２Ｑｘ", "https://l.couliapp.com/i/K7M2QX"] {
            XCTAssertFalse(SearchInput.isKeyword(text))
            XCTAssertEqual(SearchInput.resolve(text, rules: .defaults, shareDomains: ["l.couliapp.com"]),
                           .invite(code: "K7M2QX"))
        }
        XCTAssertEqual(SearchInput.resolve("https://example.invalid/i/K7M2QX", rules: .defaults, shareDomains: []),
                       .unsupported)
        XCTAssertEqual(SearchInput.resolve("邀请码 000000", rules: .defaults, shareDomains: []), .unrecognized)
        XCTAssertEqual(SearchInput.resolve("邀请码 K7M2QX " + first, rules: .defaults, shareDomains: []),
                       .product(upload: first, title: nil))
    }

    func testSensitiveAndUnrecognizedContentNeverFallsBackToKeyword() {
        for text in ["ｈｔｔｐｓ：／／ｅ．ｔｂ．ｃｎ／ａ", "例子 https://invalid.test/a", "www.invalid.test",
                     "https%3A%2F%2Fe.tb.cn%2Fa", "https%3A%2F%2Fexample%2Fa", "￥a12345678￥", "$a12345678$",
                     "₴a12345678₴",
                     "邀请码 ABCDEF", "139-0000-0000",
                     "ACCESS_TOKEN=abc", "安全验证码 523411", "/CZ0123 A123456789/", "a@invalid.test",
                     "水\u{200b}杯", "https://login.jd.com/?auth_code=abc", "两行\n文字"] {
            XCTAssertFalse(SearchInput.isKeyword(text), text)
            XCTAssertNotEqual(SearchInput.resolve(text, rules: .defaults, shareDomains: []), .keyword, text)
        }
    }

    func testClosedPlatformsAndUnknownDomainsNeverUpload() {
        var rules = ClipboardRules.defaults
        rules.limits = ClipboardLimits(platforms: ["jd"])
        for value in [first, token, "https://example.invalid/abc", "https://e.tb.cn/abc?password=abc"] {
            XCTAssertEqual(SearchInput.resolve(value, rules: rules, shareDomains: []), .unsupported)
        }
        XCTAssertTrue(SearchInput.disabledCandidate(token, rules: rules, shareDomains: []))
        XCTAssertFalse(SearchInput.disabledCandidate(first + " " + second, rules: rules, shareDomains: []))
        XCTAssertEqual(SearchInput.resolve(first + " " + second, rules: rules, shareDomains: []),
                       .product(upload: second, title: nil))
    }

    func testLimitsDoNotSilentlyCutLinksOrSubmitFragments() {
        XCTAssertEqual(SearchInput.resolve(first + " " + second, rules: ClipboardRules(maxUploadLinks: 1),
                                           shareDomains: []), .tooMany)
        for length in [501, 100_000] {
            XCTAssertEqual(SearchInput.resolve(first + String(repeating: "茶", count: length), rules: .defaults,
                                               shareDomains: []), .tooLong)
        }
    }
}

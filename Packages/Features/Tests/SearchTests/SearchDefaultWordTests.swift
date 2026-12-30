import CouliNetwork
import Foundation
import ProductSearch
import XCTest

/// `default_word` 的解析（openapi SearchDefaultWord：1～20 个 Unicode 码点，至少一个非空白字符）。
@MainActor
final class SearchDefaultWordTests: XCTestCase {
    private func load(
        _ fields: [String: Any], isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async throws -> SearchHotWords? {
        var body: [String: Any] = ["hot_words": [[String: Any]](), "keyword_routes": [[String: Any]]()]
        body.merge(fields) { $1 }
        let api = FixedReplyApi(data: try JSONSerialization.data(withJSONObject: body))
        let owner = RequestOwnership(account: nil, generation: 1, epoch: 1, pinsAccount: false)
        return await SearchHotWords.load(api: api, expected: owner, isCurrent: isCurrent)
    }

    private func hot(_ words: [String]) -> [[String: Any]] {
        words.map { ["text": $0] }
    }

    func testWordAloneIsEnough() async throws {
        let loaded = try await load(["default_word": "防晒衣"])
        let words = try XCTUnwrap(loaded, "只有默认词也要有结果")
        XCTAssertEqual(words.defaultWord, "防晒衣")
        XCTAssertEqual(words.keywords, [])
    }

    func testLengthIsCountedInCodePoints() async throws {
        let family = "👨‍👩‍👧"
        XCTAssertEqual(family.unicodeScalars.count, 5, "前提：一个字形五个码点")
        let accepted = ["伞", String(repeating: "长", count: 20), String(repeating: "🧥", count: 20),
                        String(repeating: family, count: 4)]
        for word in accepted {
            let words = try await load(["default_word": word])
            XCTAssertEqual(words?.defaultWord, word)
        }
        let rejected = [String(repeating: "长", count: 21), String(repeating: family, count: 5),
                        String(repeating: "e\u{301}", count: 11)]
        for word in rejected {
            let words = try await load(["default_word": word, "hot_words": hot(["牛奶"])])
            XCTAssertNil(words?.defaultWord, "\(word.unicodeScalars.count) 个码点，不能截断后使用")
            XCTAssertEqual(words?.keywords, ["牛奶"])
        }
    }

    func testBlankOrWrongTypeIsIgnoredWithoutLosingHotWords() async throws {
        let values: [Any] = ["", " ", " \n\t ", "\u{3000}", "\u{200D}", "a\u{202E}b", "a\nb",
                             NSNull(), 12, true, ["防晒衣"], ["text": "防晒衣"]]
        for value in values {
            let words = try await load(["default_word": value, "hot_words": hot(["牛奶"])])
            XCTAssertNil(words?.defaultWord, "\(value)")
            XCTAssertEqual(words?.keywords, ["牛奶"], "\(value)")
            let alone = try await load(["default_word": value])
            XCTAssertNil(alone?.defaultWord, "\(value)")
        }
        let absent = try await load(["hot_words": hot(["牛奶"])])
        XCTAssertNil(absent?.defaultWord)
        XCTAssertEqual(absent?.keywords, ["牛奶"])
    }

    func testHotWordsAreTheSameWithAndWithoutTheWord() async throws {
        let raw = ["雨伞", " 蓝牙   耳机 ", "雨伞", " ", String(repeating: "长", count: 21),
                   "牛奶", "充电宝", "纸巾", "拖鞋", "第十项", "第十一项"]
        let expected = ["雨伞", "蓝牙 耳机", "牛奶", "充电宝", "纸巾", "拖鞋", "第十项"]
        for word in [nil, "防晒衣", "牛奶"] as [String?] {
            let words = try await load(["hot_words": hot(raw), "default_word": word ?? NSNull()])
            XCTAssertEqual(words?.keywords, expected, "默认词 \(word ?? "无")")
            XCTAssertEqual(words?.defaultWord, word)
        }
    }

    func testReplyForAnExpiredPageGivesNothing() async throws {
        var checks = 0
        let words = try await load(["default_word": "防晒衣"]) {
            checks += 1
            return checks == 1
        }
        XCTAssertNil(words, "请求期间已失效")
        XCTAssertGreaterThan(checks, 1, "前提：响应回来后又核对了一次")
    }
}

private final class FixedReplyApi: SearchApi {
    private let data: Data

    init(data: Data) {
        self.data = data
    }

    func send(_ call: ApiCall, isValid _: @escaping @Sendable () -> Bool) async -> ApiResult {
        XCTAssertEqual(call.operationId, "getSearchHotWords")
        return .success(data: data, traceId: nil, idempotencyKey: nil)
    }

    func send(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, expected _: RequestOwnership?
    ) async -> ApiResult {
        await send(call, isValid: isValid)
    }
}

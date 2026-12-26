import CouliNetwork
import Foundation
import ProductSearch
import XCTest

@MainActor
final class SearchWordsTests: XCTestCase {
    private let owner = RequestOwnership(account: nil, generation: 1, epoch: 1).sessionOnly

    private func load(_ data: [String: Any], current: @escaping @MainActor () -> Bool = { true }) async throws
        -> SearchHotWords? {
        let encoded = try JSONSerialization.data(withJSONObject: ["code": 0, "data": data])
        let api = ManualSearchApi()
        let loader = Task { @MainActor in await SearchHotWords.load(api: api, expected: owner, isCurrent: current) }
        for _ in 0..<1000 where api.count < 1 {
            await Task.yield()
        }
        guard api.count == 1 else {
            XCTFail("配置应只请求一次")
            loader.cancel()
            return nil
        }
        XCTAssertEqual(api.call(0).operationId, "getSearchHotWords")
        XCTAssertNil(api.call(0).body)
        XCTAssertTrue((api.call(0).query ?? "").isEmpty)
        api.respond(0, try XCTUnwrap(String(bytes: encoded, encoding: .utf8)))
        return await loader.value
    }

    func testPlaceholderIndependentOfHotWordsAndNotAddedToHistory() async throws {
        let result = try await load(["default_word": "  洗衣液  ", "hot_words": [], "keyword_routes": []])
        let config = try XCTUnwrap(result)
        XCTAssertEqual(config.defaultWord, "洗衣液")
        XCTAssertTrue(config.keywords.isEmpty)
        XCTAssertNil(config.shortcut(for: "洗衣液"))
    }

    func testRejectBlankNullControlAndOverlengthDefaultWithoutLosingValidHotWords() async throws {
        for value: Any in [NSNull(), " \t ", 12, "bad\nbad", String(repeating: "字", count: 21)] as [Any] {
            let result = try await load([
                "default_word": value, "hot_words": [["text": " 奶粉 "], ["text": "奶粉"], ["text": "水瓶"]],
            ])
            XCTAssertNil(result?.defaultWord)
            XCTAssertEqual(result?.keywords, ["奶粉", "水瓶"])
        }
    }

    func testShortcutTrimsEdgesMatchesWholeWordAndRejectsStale() async throws {
        let live = Live()
        let result = try await load([
            "keyword_routes": [
                ["keyword": "Hi Me", "target": ["route": "Me"]],
                ["keyword": "hi me", "target": ["route": "Help"]],
            ],
        ], current: { live.current })
        let config = try XCTUnwrap(result)
        XCTAssertEqual(config.shortcut(for: "  hI ME ")?["route"] as? String, "Me")
        XCTAssertNil(config.shortcut(for: "hi"))
        XCTAssertNil(config.shortcut(for: "hi  me"))
        XCTAssertNil(config.shortcut(for: "hi me please"))
        live.current = false
        XCTAssertNil(config.shortcut(for: "hi me"))
    }

    private final class Live { var current = true }

    func testInputSuggestionsAreLocalOrderedAndDeduplicated() {
        let history = SearchHistory()
        history.record("Milk Tea")
        history.record("牛奶")
        history.record("milk")
        let before = history.keywords
        XCTAssertEqual(history.suggestions(prefix: "  Mi", hot: ["MILK", "Milkshake", "Tea"]),
                       ["milk", "Milk Tea", "Milkshake"])
        XCTAssertEqual(history.suggestions(prefix: "牛", hot: ["牛奶", "牛排"]), ["牛奶", "牛排"])
        XCTAssertEqual(history.suggestions(prefix: "", hot: ["牛肉"]), [])
        XCTAssertEqual(history.keywords, before)
    }

    func testHistoryRestoresTwentyEntriesAndPromotesTheLatest() {
        let history = SearchHistory()
        for index in 0..<24 {
            history.record("item \(index)")
        }
        XCTAssertEqual(history.keywords.count, 20)
        XCTAssertEqual(history.keywords.last, "item 4")
        history.record("ITEM   10")
        XCTAssertEqual(history.keywords.first, "ITEM 10")
        XCTAssertEqual(history.keywords.count, 20)
        XCTAssertFalse(history.keywords.contains("item 10"))
        history.record("   ")
        history.record(String(repeating: "字", count: 101))
        XCTAssertEqual(history.keywords.first, "ITEM 10")
        history.clear()
        XCTAssertEqual(history.keywords, [])
    }
}

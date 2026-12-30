@testable import BridgeHost
import Foundation
import XCTest

/// 统一规则写法的解释：path_patterns 是通配符，不是正则（specs/link-patterns.yaml 文件头）。两个星号匹配任意字符（含斜杠与换行），
/// 一个星号匹配不含斜杠的任意字符，其余按字面、区分大小写，整条路径匹配。用例全在 specs/link-pattern-vectors.json，三端同一份。
final class LinkPatternWildcardTests: XCTestCase {
    private static let host = "item.example.test"
    /// 包内表替身里唯一的平台域名，当前表里没有，用来分辨这次判定用的是哪一层。
    private static let bundledHost = "bundled-only.example.test"
    private static let categories = [LinkCategory.product, LinkCategory.promo, LinkCategory.unionHost]

    private var policy: ExternalNavPolicy {
        ExternalNavPolicy(bundledLinkPatterns: table([rule(LinkCategory.unionHost, Self.bundledHost)]))
    }

    private func table(_ rules: [VectorObject]) -> VectorObject {
        ["version": "t", "rules": rules]
    }

    private func rule(_ category: String, _ host: String, _ patterns: [Any] = []) -> VectorObject {
        ["platform": "taobao", "category": category, "hosts": [host], "path_patterns": patterns]
    }

    private func action(_ url: String, _ patterns: VectorObject?) -> String {
        policy.decide(url: url, isMainFrame: true, isNewWindow: false, linkPatterns: patterns).actionRaw
    }

    private func vectors() throws -> VectorObject {
        try LinkPatternVectors.root(LinkPatternVectors.patternsFile)
    }

    private func rows(_ key: String) throws -> [VectorObject] {
        try LinkPatternVectors.value(vectors(), key)
    }

    private func patterns(_ key: String) throws -> [Any] {
        try LinkPatternVectors.value(vectors(), key)
    }

    func testVectorFileIsTheSharedOne() throws {
        XCTAssertEqual(try LinkPatternVectors.sha16(LinkPatternVectors.patternsFile), "a1910f927325b8b6", "三端逐字节相同")
        XCTAssertEqual(try rows("pattern_cases").count, 99)
        XCTAssertEqual(try patterns("invalid_patterns").count, 41)
        XCTAssertEqual(try patterns("valid_patterns").count, 26)
        XCTAssertEqual(try rows("url_cases").count, 43)
    }

    func testPathPatternsAreWildcardsMatchedAgainstTheWholePath() throws {
        for category in [LinkCategory.product, LinkCategory.promo] {
            for row in try rows("pattern_cases") {
                let name: String = try LinkPatternVectors.value(row, "name")
                let pattern: String = try LinkPatternVectors.value(row, "pattern")
                let path: String = try LinkPatternVectors.value(row, "path")
                let expected: Bool = try LinkPatternVectors.value(row, "match")
                let parsed = LinkPatterns.parse(table([rule(category, Self.host, [pattern])]))
                let hits = parsed?.matches(NormalizedURL(host: Self.host, port: nil, path: path))
                XCTAssertEqual(hits.map { !$0.isEmpty }, expected, "\(category) \(name)")
            }
        }
    }

    /// 任何一条模式不合格，整张表都算坏表；union_host 的模式不参与匹配，但写了也要合格。
    func testAnyInvalidPatternMakesTheWholeTableBad() throws {
        for category in Self.categories {
            for pattern in try patterns("invalid_patterns") {
                let good = rule(LinkCategory.unionHost, "good.example.test")
                let bad = table([good, rule(category, Self.host, ["/ok", pattern])])
                XCTAssertNil(LinkPatterns.parse(bad), "\(category) \(String(reflecting: pattern))")
            }
        }
    }

    func testValidPatternsKeepTheTable() throws {
        for category in Self.categories {
            for pattern in try patterns("valid_patterns") {
                let good = table([rule(category, Self.host, [pattern])])
                XCTAssertNotNil(LinkPatterns.parse(good), "\(category) \(String(reflecting: pattern))")
            }
        }
    }

    func testTableWithAnInvalidPatternFallsBackToTheBundledTable() {
        let bad = table([
            rule(LinkCategory.unionHost, Self.host), rule(LinkCategory.product, Self.host, ["^/item$"]),
        ])
        XCTAssertNil(LinkPatterns.parse(bad))
        XCTAssertEqual(action("https://\(Self.bundledHost)/", bad), ExternalNavAction.block, "按包内表判定")
        XCTAssertEqual(action("https://\(Self.host)/item", bad), ExternalNavAction.load, "不与坏表逐条合并")
    }

    /// 真实规则表整表可用：判定取当前层，不回落到包内表。
    func testRealTableIsAcceptedAndUsedAsTheCurrentLayer() throws {
        let real = try LinkPatternVectors.table(LinkPatternVectors.realTable, in: vectors())
        let rules: [VectorObject] = try LinkPatternVectors.value(real, "rules")
        XCTAssertNotNil(LinkPatterns.parse(real))
        XCTAssertEqual(policy.table(real).count, rules.count, "规则条数")
        let url = "https://\(Self.bundledHost)/"
        XCTAssertEqual(action(url, real), ExternalNavAction.load, "当前层里没有的域名照常加载")
        XCTAssertEqual(action(url, nil), ExternalNavAction.block, "没有当前层时才用包内表")
    }

    func testURLCasesHitTheExpectedCategories() throws {
        let vectors = try vectors()
        for row in try rows("url_cases") {
            let name: String = try LinkPatternVectors.value(row, "name")
            let url: String = try LinkPatternVectors.value(row, "url")
            let expected: [String] = try LinkPatternVectors.value(row, "categories")
            let expectedAction: String = try LinkPatternVectors.value(row, "action")
            let current = try LinkPatternVectors.table(LinkPatternVectors.value(row, "table"), in: vectors)
            let normalized = try XCTUnwrap(NormalizedURL.parse(url), "\(name)：地址解析不了")
            let hits = LinkPatterns.parse(current)?.matches(normalized)
            XCTAssertEqual(hits.map { Set($0.map(\.category)) }, Set(expected), "\(name)：类别")
            XCTAssertEqual(action(url, current), expectedAction, "\(name)：去向")
            XCTAssertEqual(
                policy.canOpenInBrowser(url: url, table: policy.table(current)), expected.isEmpty,
                "\(name)：系统浏览器出口"
            )
        }
    }

    /// 星号后面紧跟组合字符时仍是通配符，组合字符按字面匹配（按 Unicode 标量切分，不按 Swift 的 Character）。
    func testAsteriskFollowedByACombiningScalarIsStillAWildcard() throws {
        for mark in ["\u{301}", "\u{FE0F}", "\u{20E3}"] {
            for (pattern, path, expected) in [
                ("/*\(mark)", "/x\(mark)", true), ("/*\(mark)", "/x", false), ("/*\(mark)", "/a/x\(mark)", false),
                ("/**\(mark)", "/a/x\(mark)", true), ("/**\(mark)/end", "/a/x\(mark)/end", true),
            ] {
                let parsed = try XCTUnwrap(LinkPatterns.parse(table([rule(
                    LinkCategory.product,
                    Self.host,
                    [pattern]
                )])))
                let hits = parsed.matches(NormalizedURL(host: Self.host, port: nil, path: path))
                XCTAssertEqual(!hits.isEmpty, expected, "\(pattern.debugDescription) \(path.debugDescription)")
            }
        }
    }

    /// product、promo 的 path_patterns 为空数组时仍是整域命中。
    func testEmptyPathPatternsStillMeanTheWholeHost() throws {
        for category in [LinkCategory.product, LinkCategory.promo] {
            let parsed = try XCTUnwrap(LinkPatterns.parse(table([rule(category, Self.host)])))
            let hits = parsed.matches(NormalizedURL(host: Self.host, port: nil, path: "/any/path"))
            XCTAssertEqual(hits.map(\.category), [category])
        }
    }
}

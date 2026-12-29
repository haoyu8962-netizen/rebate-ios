import ClientCore
import Foundation
import XCTest

/// 统一规则写法的解释（取层校验）：path_patterns 按通配符的写法检查——以 / 开头、不含 ?、#、% 与空白的字符串；
/// 任何一条不合格整张表都算坏表，取下一层。模式清单在 specs/link-pattern-vectors.json，三端同一份。
final class LinkPatternsWildcardLayerTests: XCTestCase {
    private static let categories = ["product", "promo", "union_host"]

    private func vectors() throws -> [String: Any] {
        var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: directory.appendingPathComponent("contract.lock").path) {
            let parent = directory.deletingLastPathComponent()
            guard parent.path != directory.path else { throw CocoaError(.fileNoSuchFile) }
            directory = parent
        }
        let data = try Data(contentsOf: directory.appendingPathComponent("specs/link-pattern-vectors.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// 一层配置：给定的 link_patterns。
    private func layer(_ patterns: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: ["link_patterns": patterns])
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    /// 一层配置：一条整域规则，加一条带给定模式的规则。
    private func layer(version: String, category: String, patterns: [Any]) throws -> String {
        try layer(["version": version, "rules": [
            ["platform": "jd", "category": "union_host", "hosts": ["jd.example.test"], "path_patterns": []],
            ["platform": "jd", "category": category, "hosts": ["item.jd.example.test"], "path_patterns": patterns],
        ]])
    }

    private func chosenVersion(current: String, lkg: String?, bundled: String?) throws -> String? {
        guard let json = ConfigResolver.linkPatterns(current: current, lkg: lkg, bundled: bundled) else { return nil }
        let table = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        return table?["version"] as? String
    }

    func testInvalidPatternFallsBackToTheNextLayer() throws {
        let patterns = try XCTUnwrap(vectors()["invalid_patterns"] as? [Any])
        XCTAssertEqual(patterns.count, 41)
        for category in Self.categories {
            let lkg = try layer(version: "lkg", category: category, patterns: ["/lkg/**"])
            let bundled = try layer(version: "bundled", category: category, patterns: ["/bundled/*"])
            for pattern in patterns {
                let label = "\(category) \(String(reflecting: pattern))"
                let bad = try layer(version: "bad", category: category, patterns: ["/ok", pattern])
                XCTAssertEqual(try chosenVersion(current: bad, lkg: lkg, bundled: bundled), "lkg", label)
                XCTAssertEqual(try chosenVersion(current: bad, lkg: bad, bundled: bundled), "bundled", label)
                XCTAssertNil(try chosenVersion(current: bad, lkg: nil, bundled: nil), label)
            }
        }
    }

    func testValidPatternKeepsTheCurrentLayer() throws {
        let patterns = try XCTUnwrap(vectors()["valid_patterns"] as? [Any])
        XCTAssertEqual(patterns.count, 26)
        for category in Self.categories {
            let lkg = try layer(version: "lkg", category: category, patterns: [])
            for pattern in patterns {
                let current = try layer(version: "current", category: category, patterns: [pattern])
                let label = "\(category) \(String(reflecting: pattern))"
                XCTAssertEqual(try chosenVersion(current: current, lkg: lkg, bundled: nil), "current", label)
            }
        }
    }

    /// 真实规则表整表可用：取当前层原样返回，不回落。
    func testRealTableIsTakenFromTheCurrentLayer() throws {
        let real = try XCTUnwrap(vectors()["real_table"] as? [String: Any])
        let lkg = try layer(version: "lkg", category: "product", patterns: ["/item.htm"])
        let chosen = try XCTUnwrap(ConfigResolver.linkPatterns(current: layer(real), lkg: lkg, bundled: lkg))
        let table = try JSONSerialization.jsonObject(with: Data(chosen.utf8)) as? NSDictionary
        XCTAssertEqual(table, real as NSDictionary)
    }
}

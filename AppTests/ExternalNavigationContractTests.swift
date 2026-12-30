import BridgeHost
import ClientCore
@testable import Couli
import Foundation
import Generated
import XCTest

/// BR-ATTR-29。对已锁定的三端共用向量逐条核对，包含当前表、LKG 与包内回落。
final class ExternalNavigationContractTests: XCTestCase {
    private struct Switches: Decodable {
        let productIntercept: Bool?
        let unionHostBlock: Bool?
    }

    private struct Expected: Decodable {
        let action: String?
        let notice: String?
        let parseUrl: String?
        let canOpenInBrowser: Bool?
        let tableUsed: String?
    }

    private struct Example: Decodable {
        let url: String
        let frame: String?
        let tables: [String]
        let switches: Switches?
        let basicMode: Bool?
        let download: Bool?
        let expected: Expected
        let note: String
    }

    private func snapshot(_ name: String) throws -> [String: Any] {
        let path = try SourceScan.root().appendingPathComponent("contracts/snapshot/specs/" + name + ".json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
    }

    private func vectors(_ key: String) throws -> ([Example], [String: [String: Any]]) {
        let file = try snapshot("external-navigation.vectors")
        let tables = try XCTUnwrap(file["rule_tables"] as? [String: [String: Any]])
        let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(file[key]))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try (decoder.decode([Example].self, from: data), tables)
    }

    private func table(_ example: Example, _ tables: [String: [String: Any]]) throws -> LinkPatterns {
        func layer(_ name: String) throws -> String? {
            guard example.tables.contains(name) else { return nil }
            let data = try JSONSerialization.data(withJSONObject: ["link_patterns": XCTUnwrap(tables[name])])
            return String(data: data, encoding: .utf8)
        }
        let selected = try XCTUnwrap(ConfigResolver.linkPatterns(
            current: layer("current"), lkg: layer("last_good"), bundled: layer("bundled")
        ), example.note)
        if let name = example.expected.tableUsed {
            let actual = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(selected.utf8)) as? [String: Any])
            XCTAssertEqual(actual["version"] as? String, tables[name]?["version"] as? String, example.note)
        }
        return try XCTUnwrap(LinkPatterns.parse(json: selected), example.note)
    }

    func testActionPromptAndParseAddressAgainstSharedNavigationCases() throws {
        let (cases, tables) = try vectors("navigation_cases")
        XCTAssertEqual(cases.count, 54)
        let policy = ExternalNavPolicy(bundledLinkPatterns: try XCTUnwrap(tables["bundled"]))
        let names = [ExternalNavAction.load: "allow", ExternalNavAction.toNativeProduct: "parse",
                     ExternalNavAction.block: "block", ExternalNavAction.cancelReport: "cancel"]
        for item in cases {
            let decision = try policy.decide(
                url: item.url, isMainFrame: ["main", "initial"].contains(item.frame ?? ""),
                isNewWindow: item.frame == "new_window", table: table(item, tables)
            ).applying(
                permitProduct: item.basicMode == false && item.switches?.productIntercept == true,
                blockUnion: item.switches?.unionHostBlock ?? true, download: item.download == true
            )
            let action = try XCTUnwrap(names[decision.actionRaw])
            XCTAssertEqual(action, item.expected.action, item.note)
            let notice = decision.reason == ExternalNavDecision.downloadReason ? "download" : nil
            XCTAssertEqual(action == "block" ? "union_host_blocked" : notice, item.expected.notice, item.note)
            let address = action == "parse" ? ProductIntentURL.withoutFragment(item.url) : nil
            XCTAssertEqual(address, item.expected.parseUrl, item.note)
        }
    }

    func testBrowserExitAgainstSharedCases() throws {
        let (cases, tables) = try vectors("open_in_browser_cases")
        XCTAssertEqual(cases.count, 9)
        let policy = ExternalNavPolicy(bundledLinkPatterns: try XCTUnwrap(tables["bundled"]))
        for item in cases {
            let canOpen = try policy.canOpenInBrowser(url: item.url, table: table(item, tables))
            XCTAssertEqual(canOpen, item.expected.canOpenInBrowser, item.note)
        }
        XCTAssertFalse(policy.canOpenInBrowser(url: "https://brand.example.test/", table: .empty))
    }

    func testProductionHostTableIsBundledAndCoversProductAndPromoPaths() throws {
        let source = try snapshot("link-patterns")
        let raw = try JSONSerialization.jsonObject(with: Data(DefaultConfig.linkPatternsJson.utf8)) as? NSDictionary
        XCTAssertEqual(raw, source as NSDictionary)
        let table = try XCTUnwrap(LinkPatterns.parse(json: DefaultConfig.linkPatternsJson))
        XCTAssertEqual(table.count, (source["rules"] as? [Any])?.count)
        let policy = ExternalNavPolicy(bundled: table)
        func decision(_ address: String) -> ExternalNavDecision {
            policy.decide(url: address, isMainFrame: true, isNewWindow: false, linkPatterns: nil)
        }
        for (address, platform) in [
            ("https://item.taobao.com/item.htm?sku=1", "taobao"),
            ("https://detail.tmall.com/item.htm", "taobao"), ("https://item.jd.com/12345.html", "jd"),
        ] {
            let value = decision(address)
            XCTAssertEqual(value.actionRaw, ExternalNavAction.toNativeProduct)
            XCTAssertEqual(value.match?.platform, platform)
        }
        for address in ["https://www.pinduoduo.com/", "https://item.jd.com/a/b.html",
                        "https://detail.tmall.com/itemXhtm", "https://item.taobao.com/item.htm/not-an-item"] {
            XCTAssertEqual(decision(address).actionRaw, ExternalNavAction.block)
        }
        let promo = try XCTUnwrap(NormalizedURL.parse("https://uland.taobao.com/coupon/a%0Ab/next"))
        XCTAssertTrue(table.matches(promo).contains { $0.category == LinkCategory.promo })
        XCTAssertEqual(decision("https://shop-notjd.com/").actionRaw, ExternalNavAction.load)
        XCTAssertEqual(NormalizedURL.parse("https://item.jd.com/a%FF%2F%252F")?.path, "/a�/%2F")
    }
}

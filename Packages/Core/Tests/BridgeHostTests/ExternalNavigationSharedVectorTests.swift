@testable import BridgeHost
import Foundation
import XCTest

/// 三端共用的第三方页导航向量（specs/external-navigation.vectors.json，原样拷自 rebate-platform）里，ExternalNavPolicy 的
/// 两个判定函数能表达的用例。notice 与 parse_url 不在返回值里，不比。
///
/// 不跑的用例都在 `inexpressible` 与 `normalisationCases` 里具名列出并逐条复核，条数固定，不静默跳过。
final class ExternalNavigationSharedVectorTests: XCTestCase {
    /// 判定函数的签名里没有的输入（由容器接线另判）。
    private enum MissingInput: String {
        case switches = "开关不是默认值"
        case basicMode = "基本模式"
        case download = "下载"
    }

    /// 一条导航用例。
    private struct NavigationCase {
        let note: String
        let url: String
        let frame: String
        let tables: [String]
        let action: String
        let tableUsed: String
        let missingInput: MissingInput?

        init(_ row: VectorObject) throws {
            note = try LinkPatternVectors.value(row, "note")
            url = try LinkPatternVectors.value(row, "url")
            frame = try LinkPatternVectors.value(row, "frame")
            tables = try LinkPatternVectors.value(row, "tables")
            let expected: VectorObject = try LinkPatternVectors.value(row, "expected")
            action = try LinkPatternVectors.value(expected, "action")
            tableUsed = try LinkPatternVectors.value(expected, "table_used")
            let switches: VectorObject = try LinkPatternVectors.value(row, "switches")
            let download: Bool = try LinkPatternVectors.value(row, "download")
            let basicMode: Bool = try LinkPatternVectors.value(row, "basic_mode")
            let switchesOn = ["union_host_block", "product_intercept"].allSatisfy { switches[$0] as? Bool == true }
            missingInput = download ? .download : basicMode ? .basicMode : switchesOn ? nil : .switches
        }
    }

    /// 向量的动作 → 客户端的去向。
    private static let actions = [
        "allow": ExternalNavAction.load,
        "parse": ExternalNavAction.toNativeProduct,
        "block": ExternalNavAction.block,
        "cancel": ExternalNavAction.cancelReport,
    ]

    /// 需要签名以外的输入：备注开头 → 缺的输入。
    private static let inexpressible: [String: MissingInput] = [
        "product_intercept off: product page is blocked": .switches,
        "basic mode: no parsing": .basicMode,
        "union_host_block unreadable": .switches,
        "union_host_block off (only after option B)": .switches,
        "union_host_block off governs only": .switches,
        "both switches off": .switches,
        "basic mode new window": .basicMode,
        "download response on an allowed page": .download,
        "download from a platform domain": .download,
        "download from a malformed https URL": .download,
        "blob: download": .download,
        "data: download": .download,
    ]

    /// URL 规范化由各端现行实现决定，不在本次写法统一的范围；这里按备注开头列出，值为去向。
    private static let normalisationCases = [
        "invalid port": ExternalNavAction.load,
    ]

    private func vectors() throws -> VectorObject {
        try LinkPatternVectors.root(LinkPatternVectors.navigationFile)
    }

    private func navigationCases() throws -> [NavigationCase] {
        let rows: [VectorObject] = try LinkPatternVectors.value(vectors(), "navigation_cases")
        return try rows.map(NavigationCase.init)
    }

    private func ruleTable(_ name: String) throws -> VectorObject {
        let tables: VectorObject = try LinkPatternVectors.value(vectors(), "rule_tables")
        return try LinkPatternVectors.value(tables, name)
    }

    private func policy() throws -> ExternalNavPolicy {
        try ExternalNavPolicy(bundledLinkPatterns: ruleTable("bundled"))
    }

    /// 用例声明了哪几层就给第一层；只剩包内快照时传 nil，由被测策略自行回落。
    private func current(_ tables: [String]) throws -> VectorObject? {
        let layer = try XCTUnwrap(tables.first)
        return layer == "bundled" ? nil : try ruleTable(layer)
    }

    private func decide(_ item: NavigationCase) throws -> String {
        XCTAssertTrue(["initial", "main", "subframe", "new_window"].contains(item.frame), "不认识的框架 \(item.frame)")
        return try policy().decide(
            url: item.url, isMainFrame: item.frame != "subframe", isNewWindow: item.frame == "new_window",
            linkPatterns: current(item.tables)
        ).actionRaw
    }

    /// 按备注的开头找用例，必须恰好一条。
    private func named(_ note: String, in cases: [NavigationCase]) throws -> NavigationCase {
        let found = cases.filter { $0.note.hasPrefix(note) }
        XCTAssertEqual(found.count, 1, "备注以「\(note)」开头的用例")
        return try XCTUnwrap(found.first)
    }

    func testVectorFileIsTheUpstreamOne() throws {
        XCTAssertEqual(
            try LinkPatternVectors.sha16(LinkPatternVectors.navigationFile), "bae74b31e9c04734",
            "与 rebate-platform 逐字节相同"
        )
        XCTAssertEqual(try navigationCases().count, 54)
        let browser: [VectorObject] = try LinkPatternVectors.value(vectors(), "open_in_browser_cases")
        XCTAssertEqual(browser.count, 9)
    }

    func testEveryExpressibleNavigationCaseMatches() throws {
        let cases = try navigationCases()
        let names = Array(Self.inexpressible.keys) + Array(Self.normalisationCases.keys)
        let skipped = try Set(names.map { try named($0, in: cases).note })
        XCTAssertEqual(skipped.count, 13, "跳过的条数")
        let run = cases.filter { !skipped.contains($0.note) }
        XCTAssertEqual(run.count, 41, "实际跑的条数")
        for item in run {
            XCTAssertEqual(item.tables.first, item.tableUsed, "\(item.note)：取用的层")
            XCTAssertEqual(try decide(item), Self.actions[item.action], item.note)
        }
    }

    /// 清单里的每一条确实带着判定函数没有的输入，且没有漏列。
    func testInexpressibleCasesReallyNeedInputsOutsideTheSignature() throws {
        let cases = try navigationCases()
        for (note, input) in Self.inexpressible {
            XCTAssertEqual(try named(note, in: cases).missingInput, input, note)
        }
        XCTAssertEqual(cases.filter { $0.missingInput != nil }.count, Self.inexpressible.count, "需要其他输入的用例条数")
    }

    /// 按现行 URL 规范化逐条核对；清单须与向量保持同步。
    func testNormalisationCasesFollowTheListedActions() throws {
        let cases = try navigationCases()
        for (note, actual) in Self.normalisationCases {
            let item = try named(note, in: cases)
            XCTAssertEqual(try decide(item), actual, "\(note)：去向")
            XCTAssertNotEqual(Self.actions[item.action], actual, "\(note)：清单需要更新")
        }
    }

    func testOpenInBrowserCasesMatch() throws {
        let rows: [VectorObject] = try LinkPatternVectors.value(vectors(), "open_in_browser_cases")
        let policy = try policy()
        for row in rows {
            let note: String = try LinkPatternVectors.value(row, "note")
            let expected: VectorObject = try LinkPatternVectors.value(row, "expected")
            let allowed: Bool = try LinkPatternVectors.value(expected, "can_open_in_browser")
            let table = try policy.table(current(LinkPatternVectors.value(row, "tables")))
            let url: String = try LinkPatternVectors.value(row, "url")
            XCTAssertEqual(policy.canOpenInBrowser(url: url, table: table), allowed, note)
        }
    }
}

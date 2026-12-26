import BridgeHost
import ClientCore
@testable import Couli
import Foundation
import Generated
import XCTest

final class ReleaseDefaultsTests: XCTestCase {
    private var document: [String: Any] {
        ["format": 1, "source": "production", "appVersion": "1.0", "build": "4",
         "searchStatus": ["jd": "on", "taobao": "off"]]
    }

    private func resolve(_ source: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: source)
        return ReleaseDefaults.resolve(data, version: "1.0", build: "4")
    }

    private func assertConservative(_ text: String, expectedSearch: [String: String]) throws {
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["features", "link_patterns"])
        let features = try XCTUnwrap(fields["features"] as? [String: Any])
        XCTAssertEqual(features["search_status"] as? [String: String], expectedSearch)
        let status = try XCTUnwrap(features["platform_status"] as? [String: String])
        XCTAssertEqual(Set(status.keys), Set(Platform.allCases.map(\.rawValue)))
        XCTAssertEqual(Set(status.values), ["maintenance"])
        let flags = try XCTUnwrap(features["flags"] as? [String: Bool])
        XCTAssertEqual(flags["agent.entry.visible"], false)
        XCTAssertEqual(flags["clipboard.enabled.ios"], false)
        XCTAssertEqual(flags["external_page.union_host_block"], true)
        XCTAssertEqual(flags["external_page.product_intercept"], false)
        let patterns = LinkPatterns.parse(fields["link_patterns"] as? [String: Any])
        XCTAssertFalse(try XCTUnwrap(patterns).isEmpty)
        XCTAssertFalse(text.contains("example"))
    }

    func testOnlyBuildScopedProductionSearchIsImported() throws {
        var source = document
        source["flags"] = ["agent.entry.visible": true]
        source["help_links"] = ["login_help": "example"]
        source["legal"] = ["privacy": ["version": 100]]
        try assertConservative(resolve(source), expectedSearch: ["jd": "on", "taobao": "off"])
    }

    func testMissingWrongEnvironmentOrBrokenStatusKeepsOnlySafeDefaults() throws {
        try assertConservative(ReleaseDefaults.resolve(nil, version: "1.0", build: "4"), expectedSearch: [:])
        let changes: [(String, Any)] = [
            ("format", 2), ("source", "staging"), ("appVersion", "1.1"), ("build", "3"),
            ("searchStatus", ["jd": true]), ("searchStatus", ["jd": "on", "vip": "maybe"]),
            ("searchStatus", ["other": "on"]), ("searchStatus", NSNull()),
        ]
        for (key, value) in changes {
            var source = document
            source[key] = value
            try assertConservative(resolve(source), expectedSearch: [:])
        }
    }
}

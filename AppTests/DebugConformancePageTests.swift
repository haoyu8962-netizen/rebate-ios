#if DEBUG && !STAGING && targetEnvironment(simulator)
@testable import Couli
import Foundation
import WebKit
import XCTest

@MainActor
final class DebugConformancePageTests: XCTestCase {
    func testSelectionOnlyAddsCaseAndHostQueryToTheLocalPage() throws {
        let base = try XCTUnwrap(DebugBridgeConformance.pageURL)
        let args = ["-CouliConformanceProbe", "local", "-CouliBridgeConformance", "guest", "-CouliConformanceCases"]
        let from = "auth.getUser/negative/logged_out"
        let overlay = DebugConformanceSelection(arguments: args + [from, "-CouliConformanceHost", "overlay"])
        let target = overlay.target(base)
        XCTAssertEqual(target.host, base.host)
        XCTAssertEqual(target.port, base.port)
        XCTAssertEqual(target.path, base.path)
        XCTAssertTrue(overlay.named(from))
        XCTAssertTrue(overlay.overlay)
        for invalid in ["", "one?flag=1", "two&host=other", "https://example.invalid"] {
            XCTAssertEqual(DebugConformanceSelection(arguments: args + [invalid]).target(base), base)
        }
        XCTAssertEqual(DebugConformanceSelection(arguments: ["-CouliConformanceCases", from]).target(base), base)
    }

    func testPageInPlainWebViewHasNoNativeBridge() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["COULI_CONFORMANCE"] == "1")
        let root = try XCTUnwrap(DebugBridgeConformance.pageURL)
        let id = "app.getEnv/negative/host_no_bridge"
        let url = try XCTUnwrap(URL(string: "?cases=" + id, relativeTo: root))
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 375, height: 667), configuration: configuration)
        defer { view.stopLoading() }
        view.load(URLRequest(url: url))
        let end = Date().addingTimeInterval(20)
        while Date() < end {
            let expression = "JSON.stringify(window.__RESULT__ || null)"
            if let json = try? await view.evaluateJavaScript(expression) as? String,
               let value = AppWeb.object(json), value["status"] as? String == "done" {
                XCTAssertEqual(value["bridge_present"] as? Bool, false)
                let cases = try XCTUnwrap(value["cases"] as? [[String: Any]])
                XCTAssertEqual(cases.count, 1)
                let row = try XCTUnwrap(cases.first)
                XCTAssertEqual(row["id"] as? String, id)
                XCTAssertEqual(row["pass"] as? Bool, true)
                let outcome = try XCTUnwrap(row["outcome"] as? [String: Any])
                XCTAssertEqual(outcome["ok"] as? Bool, false)
                XCTAssertEqual(outcome["code"] as? Int, 90001)
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTFail("没有收到普通网页的一致性结果")
    }
}
#endif

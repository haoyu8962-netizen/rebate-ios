import XCTest

/// 命名运行默认清单中由宿主另行驱动的分支。业务依赖仅在专用模拟器中替换。
/// 每批只选择一个权限结果；确认页面自身收到的终态、宿主形态与原生操作次数。
@MainActor
final class BridgeConformanceBatches: XCTestCase {
    private let guest = BridgeConformanceCaseList.harness.filter { $0.hasSuffix("/negative/logged_out") }
    private let timeout = BridgeConformanceCaseList.harness.filter {
        $0.hasSuffix("/timeout") && !["cs.open/timeout", "ext.openApp/timeout"].contains($0)
    }

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["COULI_CONFORMANCE"] == "1")
    }

    func testGuestRejectsBeforeAnyService() throws {
        XCTAssertEqual(guest.count, 10)
        try inspect(guest, guest: true, expected: 90401)
    }

    func testDeadlinesCancelNativeWork() throws {
        XCTAssertEqual(timeout.count, 7)
        let taps = ["clipboard.read/timeout", "net.signedRequest/timeout"]
        let calls = timeout.flatMap { id in
            let method = String(id.prefix { $0 != "/" })
            return [method + ".started", method + ".cancelled"]
        }
        try inspect(timeout, tapped: taps, expected: 90003, calls: calls)
    }

    func testStandalonePermissionAndShare() throws {
        try permissionFlow(overlay: false)
    }

    func testOverlayPermissionAndShare() throws {
        try permissionFlow(overlay: true)
    }

    private func permissionFlow(overlay: Bool) throws {
        try inspect([
            "app.getEnv/negative/host_in_app",
            "perm.request/negative/photos_granted",
            "share.open/negative/cancelled",
        ], overlay: overlay, calls: ["perm.request", "share.open"])
        for answer in ["denied", "cancelled"] {
            try inspect(["perm.request/negative/photos_" + answer], overlay: overlay, calls: ["perm.request"])
        }
    }

    func testUnsupportedExternalTargetIsRejectedBeforeTimeout() throws {
        try inspect(["ext.openApp/timeout"], expected: 90403, requiresCorrection: true)
    }

    func testSaveAndSupportNeedARealTap() throws {
        let ids = BridgeConformanceCaseList.harness.filter {
            $0.hasPrefix("media.saveImage/negative/") && !$0.hasSuffix("logged_out")
        }
        XCTAssertEqual(ids.count, 4)
        try inspect(ids + ["cs.open/timeout"], expected: 90404, requiresCorrection: true)
    }

    func testCloseDoesNotStartPendingSaveWithoutATap() throws {
        try inspect(["nav.close/negative/close_while_pending"], expected: 0)
    }

    private func inspect(
        _ ids: [String], guest: Bool = false, overlay: Bool = false, tapped: [String] = [],
        expected: Int? = nil, calls: [String] = [], requiresCorrection: Bool = false
    ) throws {
        XCTAssertTrue(Set(ids).isSubset(of: BridgeConformanceCaseList.harness))
        let host = overlay ? "overlay" : "standalone"
        let app = launch(ids, guest: guest, host: host)
        defer { app.terminate() }
        let summary = app.staticTexts["conformance.summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 18))
        let limit = Date().addingTimeInterval(tapped.isEmpty ? 35 : 90)
        while !summary.label.contains("done"), Date() < limit {
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertTrue(summary.label.contains("done"), summary.label)
        let context = app.staticTexts["conformance.host"].firstMatch
        XCTAssertTrue(context.waitForExistence(timeout: 5))
        XCTAssertEqual(context.label, host)
        for id in tapped {
            let button = app.webViews.firstMatch.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 6), id)
            button.tap()
        }
        let report = try report(app: app, ids: ids)
        for id in ids {
            let row = try XCTUnwrap(report.item(id))
            XCTAssertEqual(row.trigger, "harness", id)
            XCTAssertEqual(row.pass, !requiresCorrection, "\(row)")
            let code = expected ?? (id.contains("cancelled") ? 90004 : 0)
            XCTAssertEqual(row.ok, code == 0, "\(row)")
            XCTAssertEqual(row.code, code == 0 ? nil : code, "\(row)")
            print("COULI_H5 \(host) \(id) code=\(code) match=\(!requiresCorrection)")
        }
        let counters = app.staticTexts["conformance.calls"].firstMatch
        if calls.isEmpty {
            XCTAssertFalse(counters.exists)
        } else {
            XCTAssertTrue(counters.waitForExistence(timeout: 5))
            XCTAssertEqual(counters.label, calls.sorted().map { "\($0)=1" }.joined(separator: " "))
        }
    }

    private func report(app: XCUIApplication, ids: [String]) throws -> ConformanceReport {
        let field = app.staticTexts["conformance.result"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        let end = Date().addingTimeInterval(40)
        var last: ConformanceReport?
        repeat {
            if let value = ConformanceReport(field.label) {
                last = value
                if value.status == "done", value.cases.allSatisfy({ $0.outcome != nil }) {
                    XCTAssertEqual(value.cases.map(\.id).sorted(), ids.sorted())
                    XCTAssertTrue(value.unknownCases.isEmpty)
                    return value
                }
            }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < end
        XCTFail("一致性页仍有未结束的命名用例：\(last?.cases ?? [])")
        return try XCTUnwrap(last)
    }

    private func launch(_ ids: [String], guest: Bool, host: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-CouliPrivacyPreset", "consented", "-CouliUpdateScenario", "normal", "-CouliFakeLoginServer",
            "-CouliBridgeConformance", guest ? "guest" : "logged_in", "-CouliConformanceOffline",
            "-CouliConformanceProbe", "local", "-CouliConformanceCases", ids.joined(separator: ","),
            "-CouliConformanceHost", host,
        ]
        app.launch()
        return app
    }
}

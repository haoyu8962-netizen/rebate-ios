#if targetEnvironment(simulator)
import Foundation
import XCTest

/// 补充 APP-04 本机命名批次。只点固定测试页的按钮，沿用 BridgeConformanceBatches 的未点 90404 反例。
/// 网页源、授权、下载和系统写入均由专用测试入口隔离，WKWebView 点击和桥分派保持原路径。
@MainActor
final class BridgePhotoTapUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["COULI_CONFORMANCE"] == "1")
    }

    func testStandaloneGranted() throws {
        try inspect(.granted, host: "standalone")
    }

    func testOverlayGranted() throws {
        try inspect(.granted, host: "overlay")
    }

    func testStandalonePartial() throws {
        try inspect(.partial, host: "standalone")
    }

    func testOverlayPartial() throws {
        try inspect(.partial, host: "overlay")
    }

    func testStandaloneAllFailed() throws {
        try inspect(.failed, host: "standalone")
    }

    func testOverlayAllFailed() throws {
        try inspect(.failed, host: "overlay")
    }

    func testStandaloneDenialRecordsContractDisagreement() throws {
        try inspect(.denied, host: "standalone")
    }

    func testOverlayDenialRecordsContractDisagreement() throws {
        try inspect(.denied, host: "overlay")
    }

    func testStandaloneCancelled() throws {
        try inspect(.cancelled, host: "standalone")
    }

    func testOverlayCancelled() throws {
        try inspect(.cancelled, host: "overlay")
    }

    func testStandaloneClosedBeforeLateGrant() throws {
        try inspect(.closing, host: "standalone")
    }

    func testOverlayClosedBeforeLateGrant() throws {
        try inspect(.closing, host: "overlay")
    }

    private func inspect(_ kind: BridgePhotoCase, host: String) throws {
        let app = XCUIApplication()
        app.launchArguments += [
            "-CouliPrivacyPreset", "consented", "-CouliUpdateScenario", "normal", "-CouliFakeLoginServer",
            "-CouliBridgeConformance", "logged_in", "-CouliConformanceOffline",
            "-CouliConformanceProbe", "local", "-CouliConformanceCases", "media.saveImage/normal",
            "-CouliConformanceHost", host, "-CouliConformanceInteractive", "-CouliConformancePhoto", kind.rawValue,
        ]
        app.launch()
        defer { app.terminate() }
        let context = app.staticTexts["conformance.host"].firstMatch
        XCTAssertTrue(context.waitForExistence(timeout: 18))
        XCTAssertEqual(context.label, host)
        let web = app.webViews.firstMatch
        let save = web.buttons["photo.save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertTrue(save.isHittable)
        XCTAssertFalse(app.staticTexts["conformance.closed"].firstMatch.exists)
        let initial = try observation(app, "专用相册测试页首帧") { _ in true }
        initial.checkIdleOrWaiting(kind, host: host, waiting: false)
        checkVisiblePrompt(nil, in: web)
        save.tap()
        if kind == .closing {
            try closeWhileWaiting(app, host: host)
        } else {
            try finishOnPage(app, kind: kind, host: host)
        }
    }

    private func finishOnPage(_ app: XCUIApplication, kind: BridgePhotoCase, host: String) throws {
        let report = try observation(app, "原生和网页均收到保存终态") {
            !$0.native.isEmpty && !$0.web.isEmpty && (kind.prompt == nil || !$0.prompts.isEmpty)
        }
        try report.checkTerminal(kind, host: host)
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.exists)
        XCTAssertFalse(app.staticTexts["conformance.closed"].firstMatch.exists)
        checkVisiblePrompt(kind.prompt?.text, in: web)
        let final = try observation(app, "回读单次终态") { _ in true }
        try final.checkTerminal(kind, host: host)
        if kind == .denied {
            // 03 §5.3 拒绝后 90004。H5 cases.ts 的 photos_denied 要求 0 及失败明细，仍未对齐。
            print("APP04_PHOTO host=\(host) denied ios=\(kind.code) h5Expected=0 aligned=false")
        }
        record(final)
    }

    private func closeWhileWaiting(_ app: XCUIApplication, host: String) throws {
        let pending = try observation(app, "真实点击后授权待定") { $0.ask > 0 }
        pending.checkIdleOrWaiting(.closing, host: host, waiting: true)
        let web = app.webViews.firstMatch
        checkVisiblePrompt(nil, in: web)
        let close = web.buttons["photo.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(close.isHittable)
        close.tap()
        let closed = app.staticTexts["conformance.closed"].firstMatch
        XCTAssertTrue(closed.waitForExistence(timeout: 8))
        UIWait.until("关闭后移除网页", ceiling: 8) { !web.exists }
        let before = try observation(app, "关闭时结算导航和挂起保存") { $0.native.count >= 2 }
        try before.checkTerminal(.closing, host: host)
        let resume = app.buttons["conformance.photo.resume"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertTrue(resume.isHittable)
        resume.tap()
        let after = try observation(app, "迟到授权已实际返回") { $0.late > 0 }
        try after.checkTerminal(.closing, host: host, resumed: true)
        XCTAssertTrue(closed.exists)
        XCTAssertFalse(web.exists)
        XCTAssertEqual(try sortedJSON(before.native), try sortedJSON(after.native))
        XCTAssertEqual(try sortedJSON(before.web), try sortedJSON(after.web))
        record(after)
    }

    /// 逐行查看网页的可见反馈，另外用 prompts 数组核对实际展示次数。
    private func checkVisiblePrompt(_ expected: String?, in web: XCUIElement) {
        let messages = [BridgePhotoCase.granted, .partial, .failed].compactMap { $0.prompt?.text }
        for text in messages {
            let matches = web.staticTexts.matching(NSPredicate(format: "label == %@", text))
            if text == expected {
                let message = matches.firstMatch
                XCTAssertTrue(message.waitForExistence(timeout: 5), text)
                XCTAssertEqual(matches.count, 1, text)
                XCTAssertFalse(message.frame.isEmpty)
                XCTAssertTrue(web.frame.intersects(message.frame), text)
            } else {
                XCTAssertEqual(matches.count, 0, text)
            }
        }
    }

    private func observation(
        _ app: XCUIApplication, _ stage: String, until ready: (BridgePhotoEvidence) -> Bool
    ) throws -> BridgePhotoEvidence {
        let field = app.staticTexts["conformance.photo"].firstMatch
        var observed: BridgePhotoEvidence?
        UIWait.until(stage, ceiling: 12) {
            guard field.exists, let sample = BridgePhotoEvidence(field.label), ready(sample) else { return false }
            observed = sample
            return true
        }
        return try XCTUnwrap(observed, stage)
    }

    private func sortedJSON(_ values: [BridgePhotoEvidence.Object]) throws -> Data {
        try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
    }

    private func record(_ result: BridgePhotoEvidence) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "local-photo-" + result.host + "-" + result.scenario
        shot.lifetime = .keepAlways
        add(shot)
        let received = result.web.compactMap { $0["id"] as? String }.joined(separator: ",")
        print("APP04_PHOTO host=\(result.host) case=\(result.scenario) requests=\(result.requests.count) "
            + "native=\(result.native.count) web=\(result.web.count) received=[\(received)] "
            + "ask=\(result.ask) fetch=\(result.fetch) write=\(result.write) saved=\(result.saved) "
            + "prompts=\(result.prompts) late=\(result.late)")
    }
}
#endif

import XCTest

@MainActor
final class LocalCheckUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        try DedicatedSimulator.launch(app)
    }

    func testRunAllReopenEveryDetailExportCancelAndConfirmClear() throws {
        tap("home.run")
        require("home.complete", timeout: 30)
        for (page, sample) in [
            ("share", "taobao.text"), ("paste", "tb_short.1"), ("jump", "taobao"), ("callback", "tb_valid"),
        ] {
            try relaunch()
            tap("home." + page)
            let id = page + "." + sample
            tap("result." + id)
            require("details." + id)
        }

        try relaunch()
        tap("home.summary")
        tap("results.export")
        require("results.saved")
        try relaunch()
        tap("home.summary")
        tap("results.clear")
        tap("cancel.clear")
        try relaunch()
        tap("home.jump")
        require("result.jump.taobao")
        try clearAndVerifyAfterRelaunch()
    }

    func testSinglePageRunFromEmptyStoreSurvivesRelaunch() throws {
        tap("home.summary")
        if !element("results.empty").waitForExistence(timeout: 2) {
            tap("results.clear")
            tap("confirm.clear")
            require("results.empty")
        }
        try relaunch()
        tap("home.callback")
        tap("page.run")
        tap("result.callback.tb_valid")
        require("details.callback.tb_valid")
        try relaunch()
        tap("home.callback")
        require("result.callback.tb_valid")
        try relaunch()
        tap("home.jump")
        require("page.run")
        XCTAssertFalse(element("result.jump.taobao").exists, "单页检查不应运行其他页面")
        try clearAndVerifyAfterRelaunch()
    }

    func testPasteShowsSeparateObservedSummariesForLinksAndTokens() {
        tap("home.paste")
        tap("page.run")
        require("paste.summary.tb_short", timeout: 20)
        require("paste.summary.tb_token")
    }

    private func clearAndVerifyAfterRelaunch() throws {
        try relaunch()
        tap("home.summary")
        tap("results.clear")
        tap("confirm.clear")
        require("results.empty")
        try relaunch()
        tap("home.summary")
        require("results.empty")
    }

    private func relaunch() throws {
        try DedicatedSimulator.launch(app, restarting: true)
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    // 原生 List 会推迟创建屏幕外的行。只在目标不可见时滚动。
    private func visible(_ id: String, timeout: TimeInterval) -> XCUIElement {
        let target = element(id)
        if target.waitForExistence(timeout: timeout), target.isHittable {
            return target
        }
        for _ in 0..<6 {
            if target.exists, target.frame.midY < app.frame.minY + app.frame.height / 3 {
                app.swipeDown()
            } else {
                app.swipeUp()
            }
            if target.waitForExistence(timeout: 1), target.isHittable {
                break
            }
        }
        XCTAssertTrue(target.exists && target.isHittable, "没有找到可见的 \(id)")
        return target
    }

    private func tap(_ id: String) {
        let target = visible(id, timeout: 3)
        XCTAssertTrue(target.isEnabled, "\(id) 不可点击")
        target.tap()
    }

    private func require(_ id: String, timeout: TimeInterval = 3) {
        _ = visible(id, timeout: timeout)
    }
}

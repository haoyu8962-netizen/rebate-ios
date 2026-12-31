import XCTest

/// 用独立模拟器和 Debug 夹具走商品分享的真实页面。正式入口仍服从 routes.json。
@MainActor
final class ShareImageFlowTests: XCTestCase, TradeUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        if didLaunch {
            resetFakeSession()
        }
    }

    private var didLaunch = false

    private func editor(_ extra: [String] = []) -> XCUIApplication {
        let app = launch(["-CouliRouteAvailable", "ProductShare", "-CouliFakeTipsRead"] + extra)
        didLaunch = true
        product(app, "tb:t-ok")
        let share = element(app, "product.share")
        XCTAssertTrue(share.waitForExistence(timeout: 12), "已绑手机的合资格会员应能从正常商品进入分享")
        share.tap()
        let save = element(app, "share.save")
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        for _ in 0..<4 where !save.isHittable {
            app.swipeUp()
        }
        UIWait.until("素材加载完毕，默认选中首张", ceiling: 8) { save.isHittable && save.isEnabled }
        return app
    }

    func testShareEditorSelectionAndPreview() {
        let app = editor()
        let save = element(app, "share.save")
        let toggle = element(app, "share.selectAll")
        toggle.tap()
        toggle.tap()
        XCTAssertFalse(save.isEnabled)
        element(app, "share.tile.0").tap()
        XCTAssertTrue(element(app, "share.preview.save").waitForExistence(timeout: 6))
        element(app, "share.preview.select").tap()
        element(app, "share.preview.close").tap()
        UIWait.until("返回保留大图选择", ceiling: 5) { save.exists && save.isEnabled }
    }

    func testPermissionAppearsOnceOnPreviewAndThenInEditor() {
        let app = editor(["-CouliFakeShare", "photoPrompt"])
        element(app, "share.tile.0").tap()
        let single = element(app, "share.preview.save")
        XCTAssertTrue(single.waitForExistence(timeout: 6))
        single.tap()
        let prompt = app.alerts["用于把商品海报、邀请海报保存到你的相册"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        XCTAssertEqual(app.alerts.count, 1)
        XCTAssertEqual(prompt.buttons.count, 1)
        save(app, "share-permission-preview")
        prompt.buttons["继续"].tap()
        // 失败提示约 2 秒就消失，点完先盯它；弹窗收起、按钮恢复会一直保持，放在后面查不会漏。
        let failure = app.staticTexts["图片保存失败，请稍后重试"]
        UIWait.until("点「继续」后出现「图片保存失败，请稍后重试」提示", ceiling: 5) { failure.exists }
        save(app, "share-permission-unavailable")
        UIWait.until("用途说明只出现一次", ceiling: 5) { !app.alerts.firstMatch.exists && single.isEnabled }
        single.tap()
        cancelGuide(app, name: "share-settings-preview")
        element(app, "share.preview.close").tap()
        let batch = element(app, "share.save")
        UIWait.until("没有遗留弹窗", ceiling: 5) { batch.isHittable && batch.isEnabled }
        batch.tap()
        cancelGuide(app, name: "share-settings-editor")
        XCTAssertTrue(batch.isEnabled)
    }

    private func cancelGuide(_ app: XCUIApplication, name: String) {
        let guide = app.alerts["没有相册权限，无法保存图片。可以在系统设置中开启"]
        XCTAssertTrue(guide.waitForExistence(timeout: 8))
        XCTAssertEqual(app.alerts.count, 1)
        XCTAssertEqual(guide.buttons.count, 2)
        XCTAssertTrue(guide.buttons["去设置"].isHittable)
        XCTAssertFalse(app.staticTexts["图片保存失败，请稍后重试"].exists)
        save(app, name)
        guide.buttons["取消"].tap()
        UIWait.until("取消后关闭设置引导", ceiling: 5) { !app.alerts.firstMatch.exists }
    }

    func testSimulatorSaveOneThenTwoDeduplicatesAcrossPreview() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["COULI_TEST_PHOTO_ADD"] == "1")
        let app = editor()
        save(app, "share-editor")
        element(app, "share.tile.0").tap()
        let single = element(app, "share.preview.save")
        XCTAssertTrue(single.waitForExistence(timeout: 6))
        save(app, "share-preview")
        single.tap()
        XCTAssertTrue(app.staticTexts["已保存 1 张图片到相册"].waitForExistence(timeout: 10))
        single.tap()
        XCTAssertTrue(app.staticTexts["这张图片已保存到相册，没有重复保存"].waitForExistence(timeout: 5))
        element(app, "share.preview.close").tap()
        element(app, "share.selectAll").tap()
        let batch = element(app, "share.save")
        batch.tap()
        XCTAssertTrue(app.staticTexts["已保存 1 张图片到相册"].waitForExistence(timeout: 10))
        batch.tap()
        XCTAssertTrue(app.staticTexts["所选图片已保存到相册，没有重复保存"].waitForExistence(timeout: 5))
    }
}

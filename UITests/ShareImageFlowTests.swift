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

    private func editor() -> XCUIApplication {
        let app = launch(["-CouliRouteAvailable", "ProductShare", "-CouliFakeTipsRead"])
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

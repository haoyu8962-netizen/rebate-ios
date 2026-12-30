import XCTest

extension MeShotTests {
    func testPersonalCopyDownloadAndCancel() {
        let app = copyEntry("ready")
        defer { resetFakeSession() }
        tap(app, "risk.copy")
        let button = element(app, "copy.download")
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        XCTAssertFalse(app.textFields.firstMatch.exists)
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        save(app, "copy-ready")
        button.tap()
        let saveButton = app.buttons.matching(NSPredicate(format: "label IN %@", ["保存", "Save"])).firstMatch
        guard saveButton.waitForExistence(timeout: 12) else { return XCTFail("没有进入系统保存位置选择器") }
        // 在本机目录内左上角是返回键。向下收起系统表单，不触碰保存按钮和用户目录。
        let anchor = app.coordinate(withNormalizedOffset: .zero)
        let top = anchor.withOffset(CGVector(dx: app.frame.width * 0.32, dy: saveButton.frame.midY))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        top.press(forDuration: 0.08, thenDragTo: bottom)
        UIWait.until("未关闭保存位置选择器", ceiling: 6) { !saveButton.exists }
        UIWait.until("取消保存后仍可重新申请", ceiling: 8) { button.isHittable && button.isEnabled }
        XCTAssertFalse(element(app, "copy.notice").exists)
    }

    func testPersonalCopyExpiryUsesNeutralEmptyState() {
        let app = copyEntry("expired")
        defer { resetFakeSession() }
        tap(app, "risk.copy")
        tap(app, "copy.download")
        XCTAssertTrue(app.staticTexts["这份副本已不可下载"].waitForExistence(timeout: 12))
        XCTAssertFalse(element(app, "copy.download").exists)
        save(app, "copy-expired")
    }

    func testPersonalCopyHiddenWithoutAnActiveFile() {
        let app = copyEntry("empty")
        defer { resetFakeSession() }
        XCTAssertTrue(element(app, "risk.primary").waitForExistence(timeout: 12))
        pause(1)
        XCTAssertFalse(element(app, "risk.copy").exists)
    }

    private func copyEntry(_ mode: String) -> XCUIApplication {
        let app = me("me=banned,copies=" + mode, ["-CouliRouteAvailable", "DataCopy"])
        tap(app, "me.wallet")
        XCTAssertTrue(element(app, "risk.primary").waitForExistence(timeout: 15))
        return app
    }
}

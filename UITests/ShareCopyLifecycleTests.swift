import XCTest

/// F-SHARE-08、AC-S1-132。后台与手动取消都必须作废原凭条，后续复制要生成全新的确认。
extension ShareCopyFlowTests {
    private enum IsolationError: Error {
        case conflictingClipboardArguments
        case missingCounters
        case unexpectedSystemActivity
        case failedToBackground
        case unsafeDragTarget
    }

    /// 覆盖测试宿主的每次启动。与 TradeUITest.launch 配合，保留已有参数，不叠加同名开关。
    func isolatedArguments(_ extra: [String]) throws -> [String] {
        let inherited = XCUIApplication().launchArguments
        let existing = inherited + extra
        var args = extra
        if !existing.contains("-CouliClipboardImportFixture") {
            args += ["-CouliClipboardImportFixture", "unavailable"]
        }
        if !existing.contains("-CouliClipboardDiagnostics") {
            args.append("-CouliClipboardDiagnostics")
        }
        try checkClipboardArguments(inherited + args)
        return args
    }

    func checkClipboardArguments(_ args: [String]) throws {
        let key = "-CouliClipboardImportFixture"
        guard args.filter({ $0 == key }).count == 1, let index = args.firstIndex(of: key),
              args.indices.contains(index + 1), args[index + 1] == "unavailable",
              args.filter({ $0 == "-CouliClipboardDiagnostics" }).count == 1 else {
            throw IsolationError.conflictingClipboardArguments
        }
    }

    /// 只核对应用内计数，不索取剪贴板内容，也不改自动识别开关或自写记录。
    func checkClipboardCounters(_ app: XCUIApplication) throws {
        let counter = element(app, "clipboard.debug")
        guard counter.waitForExistence(timeout: 6) else { throw IsolationError.missingCounters }
        let counts = counter.label.components(separatedBy: " last=").first
        let expected = "detect=0 parse=0 writes=0"
        XCTAssertEqual(counts, expected)
        guard counts == expected else { throw IsolationError.unexpectedSystemActivity }
    }

    /// 与 TradeUITest.resetFakeSession 一样退出本机假登录，冷启动阶段也使用不可用的读取替身。
    func resetShareSession() throws {
        let app = XCUIApplication()
        app.launchArguments += try isolatedArguments([
            "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
            "-CouliFakeTradeNoExternal",
        ])
        try checkClipboardArguments(app.launchArguments)
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30))
        try checkClipboardCounters(app)
    }

    func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension ShareCopyFlowTests {
    func testHomeAndReturnInvalidatesCopyAndAllowsFreshReceipt() throws {
        let page = try editor(.installed)
        let app = page.app
        try copy(.token, in: page)
        receipt(page, expected: page.token, message: copied, canOpen: true, shot: "before-home")
        // 只校验这张半屏和关闭控件，不点按，必须由生命周期本身触发失效。
        let close = try receiptButton(app, "share.receipt.close")
        XCTAssertTrue(close.isHittable)
        guard UIWait.pressHomeAndWaitForBackgroundSave(app, ceiling: 20),
              UIWait.until("分享页确实进入后台", ceiling: 10, {
                  app.state == .runningBackground || app.state == .runningBackgroundSuspended
              }) else { throw IsolationError.failedToBackground }
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        try cancelled(page, written: page.token, shot: "returned-from-home")
        XCTAssertFalse(close.exists)
        try copy(.text, in: page)
        receipt(page, expected: page.fullText, message: copied, canOpen: true, shot: "fresh-after-home")
        try back(page, written: page.fullText)
        try cancelled(page, written: page.fullText, shot: "after-home-back")
    }

    func testCloseAndSwipeDownBothAllowAnotherCopy() throws {
        let page = try editor(.installed)
        let app = page.app
        try copy(.text, in: page)
        receipt(page, expected: page.fullText, message: copied, canOpen: true, shot: "before-close")
        try receiptButton(app, "share.receipt.close").tap()
        try cancelled(page, written: page.fullText, shot: "after-close")
        try copy(.token, in: page)
        receipt(page, expected: page.token, message: copied, canOpen: true, shot: "before-swipe")
        try dragTokenSheetDown(app)
        try cancelled(page, written: page.token, shot: "after-swipe")
        try copy(.text, in: page)
        receipt(page, expected: page.fullText, message: copied, canOpen: true, shot: "fresh-after-swipe")
        try back(page, written: page.fullText)
    }

    func testOpenFailureHintClearsAndNewReceiptCanBeCancelled() throws {
        let page = try editor(.failed)
        let app = page.app
        try copy(.text, in: page)
        receipt(page, expected: page.fullText, message: copied, canOpen: true, shot: "before-open-error")
        let hint = app.staticTexts["未能打开微信，请手动粘贴分享"]
        try receiptButton(app, "share.receipt.openWechat").tap()
        XCTAssertTrue(hint.waitForExistence(timeout: 6))
        capture(app, "open-error-hint")
        XCTAssertTrue(hint.waitForNonExistence(timeout: 12))
        try cancelled(page, written: page.fullText, shot: "open-error-cleared")
        try copy(.token, in: page)
        receipt(page, expected: page.token, message: copied, canOpen: true, shot: "fresh-after-open-error")
        XCTAssertFalse(hint.exists)
        try back(page, written: page.token)
        try cancelled(page, written: page.token, shot: "cancelled-after-open-error")
    }

    /// 拖动已核验的口令半屏标题，避开关闭按钮和正文滚动区，不用点击关闭补救下滑失败。
    private func dragTokenSheetDown(_ app: XCUIApplication) throws {
        let close = try receiptButton(app, "share.receipt.close")
        let title = app.staticTexts["只复制淘口令"].firstMatch
        guard title.exists, title.isHittable, title.label == "只复制淘口令",
              abs(title.frame.midY - close.frame.midY) < close.frame.height,
              title.frame.maxX <= close.frame.minX, app.state == .runningForeground else {
            throw IsolationError.unsafeDragTarget
        }
        let start = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96))
        start.press(forDuration: 0.12, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }

    private func cancelled(_ page: Page, written: String, shot: String) throws {
        let app = page.app
        try checkEditor(page, written: written, opened: false)
        XCTAssertEqual(element(app, "share.copy.text").label, page.fullText)
        XCTAssertFalse(app.staticTexts[copied].exists)
        XCTAssertFalse(app.staticTexts["未能打开微信，请手动粘贴分享"].exists)
        XCTAssertFalse(app.staticTexts["复制失败，请重试"].exists)
        XCTAssertEqual(app.alerts.count, 0)
        for id in ["clipboard.prompt", "clipboard.invitePrompt", "clipboard.cardList"] {
            XCTAssertFalse(element(app, id).exists, id)
        }
        capture(app, shot)
    }
}

import XCTest

/// F-SHARE-08/10、AC-S1-132、phCopy。只点本机 Debug 夹具的复制与打开按钮。
/// TradeUITest.launch 同时打开假服务、假登录及禁止交易外跳。回执和内存替身的读数独立比对。
@MainActor
final class ShareCopyFlowTests: XCTestCase, TradeUITest {
    enum Mode: String {
        case installed, unknown, notInstalled, disabled, failed, writeFailed
    }

    enum CopyItem: String {
        case text = "share.copyText"
        case token = "share.copyCode"
    }

    private enum Refused: Error {
        case debugSimulatorRequired, mismatchedLaunch, mismatchedReceipt
        case missingLocalCopyFixture, unexpectedMaterial
        case unreachableControl(String)
    }

    struct Page {
        let app: XCUIApplication
        let token: String

        // DebugFakeShare 的编号随本进程生成的分享记录递增。只从页面读取经校验的编号。
        var fullText: String {
            """
            全脂纯牛奶 250ml × 24 盒 整箱装 早餐奶 学生奶
            券后 ¥46.78 · 12-01 取价
            券前价 ¥56.78
            券面额 ¥10
            复制 \(token) 打开淘宝
            券后价按单件计算，不含运费及会员价等优惠，以下单页为准
            """
        }
    }

    let copied = "已复制，可以打开微信粘贴给好友"
    private var simulatorID: UUID?
    private var launchedApp: XCUIApplication?
    private var fixtureMode: Mode?
    private var previousWrite = ""
    private var pendingCopy: String?

    override func setUp() async throws {
        continueAfterFailure = false
        simulatorID = try debugSimulator()
    }

    // verify.sh 按 UDID 跑 Debug，目标可由 CI 指定，也可由脚本选取。
    private func debugSimulator() throws -> UUID {
        #if DEBUG && !STAGING && targetEnvironment(simulator)
        guard let raw = ProcessInfo.processInfo.environment["SIMULATOR_UDID"],
              let id = UUID(uuidString: raw), id.uuidString != "00000000-0000-0000-0000-000000000000" else {
            throw Refused.debugSimulatorRequired
        }
        return id
        #else
        throw Refused.debugSimulatorRequired
        #endif
    }

    override func tearDown() async throws {
        if launchedApp != nil {
            try resetShareSession()
        }
    }

    func testInstalledCopiesFullThenTokenAndOnlyOpensOnRequest() throws {
        let page = try editor(.installed)
        try copy(.text, in: page)
        receipt(page, expected: page.fullText, message: copied, canOpen: true, shot: "installed-full")
        try back(page, written: page.fullText)
        try copy(.token, in: page)
        receipt(page, expected: page.token, message: copied, canOpen: true, shot: "installed-token")
        try open(page, written: page.token)
    }

    func testUnknownAvailabilityStillOffersExplicitOpen() throws {
        let page = try editor(.unknown)
        try copy(.text, in: page)
        receipt(page, expected: page.fullText, message: copied, canOpen: true, shot: "unknown-full")
        try open(page, written: page.fullText)
    }

    func testNotInstalledExplainsWhyOnlyBackIsAvailable() throws {
        let page = try editor(.notInstalled)
        try copy(.token, in: page)
        receipt(page, expected: page.token, message: "未安装微信，可以复制后分享",
                canOpen: false, shot: "not-installed-token")
        try back(page, written: page.token)
    }

    func testDisabledDoesNotClaimWechatIsMissing() throws {
        let page = try editor(.disabled)
        try copy(.text, in: page)
        receipt(page, expected: page.fullText, message: "已复制", canOpen: false, shot: "disabled-full")
        try back(page, written: page.fullText)
    }

    func testFailedOpenKeepsCopyAndShowsNeutralFailure() throws {
        let page = try editor(.failed)
        try copy(.token, in: page)
        receipt(page, expected: page.token, message: copied, canOpen: true, shot: "failed-before-open")
        try receiptButton(page.app, "share.receipt.openWechat").tap()
        XCTAssertTrue(page.app.staticTexts["未能打开微信，请手动粘贴分享"].waitForExistence(timeout: 6))
        capture(page.app, "failed-open")
        try checkEditor(page, written: page.token, opened: false)
    }

    func testWriteFailureShowsNoSuccessReceiptOrOpenAction() throws {
        let page = try editor(.writeFailed)
        try copy(.text, in: page)
        XCTAssertTrue(page.app.staticTexts["复制失败，请重试"].waitForExistence(timeout: 6))
        capture(page.app, "failed-write")
        assertNoReceipt(page.app)
        XCTAssertFalse(page.app.staticTexts[copied].exists)
        XCTAssertFalse(element(page.app, "share.localWechatOpened").exists)
        XCTAssertTrue(element(page.app, "share.copyText").isHittable)
        XCTAssertEqual(element(page.app, "share.copy.text").label, page.fullText)
        try checkWrite(page.app, expected: "")
    }

    func testBackKeepsEditsAndImageSelectionWithoutOpeningAnything() throws {
        let page = try editor(.installed)
        let app = page.app
        let edited = try editText(page)
        let selectAll = try inEditor(app, "share.selectAll")
        let selected = element(app, "share.selected")
        UIWait.until("两张素材就绪，默认选中第一张", ceiling: 8) {
            selected.label.contains("1 / 2") && selectAll.label == "全选"
        }
        selectAll.tap()
        UIWait.until("图片已全选", ceiling: 6) { selected.label.contains("2 / 2") }
        let all = selected.label
        let save = try inEditor(app, "share.save")
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(element(app, "share.share").isHittable)
        try checkWrite(app, expected: "")
        try copy(.text, in: page, edited: edited)
        receipt(page, expected: edited, message: copied, canOpen: true, shot: "edited-full")
        try back(page, written: edited)
        XCTAssertEqual(element(app, "share.copy.text").label, edited)
        XCTAssertTrue(element(app, "share.copy.editedTag").exists)
        XCTAssertEqual(selected.label, all)
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(element(app, "share.share").isEnabled)
        capture(app, "edited-back")
        try inEditor(app, "share.copy.edit").tap()
        try inEditor(app, "share.copy.cancel").tap()
        XCTAssertTrue(element(app, "share.copy.text").waitForExistence(timeout: 5))
        XCTAssertEqual(element(app, "share.copy.text").label, edited)
        try checkWrite(app, expected: edited)
    }

    func testNarrowLargeTextCanReachBackAndOpen() throws {
        let page = try editor(.installed, extra: [
            "-CouliDebugLayoutWidth", "320",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
        ])
        capture(page.app, "narrow-200-editor")
        try copy(.text, in: page)
        receipt(page, expected: page.fullText, message: copied, canOpen: true, shot: "narrow-200-full")
        try back(page, written: page.fullText)
        try copy(.token, in: page)
        receipt(page, expected: page.token, message: copied, canOpen: true, shot: "narrow-200-token")
        try open(page, written: page.token)
    }
}

extension ShareCopyFlowTests {
    func editor(_ mode: Mode, extra: [String] = []) throws -> Page {
        let app = launch(try isolatedArguments([
            "-CouliRouteAvailable", "ProductShare", "-CouliFakeTipsRead", "-CouliFakeShareCopy", mode.rawValue,
        ] + extra))
        launchedApp = app
        fixtureMode = mode
        try checkLaunch(app)
        try checkClipboardCounters(app)
        product(app, "tb:t-ok")
        let entry = element(app, "product.share")
        XCTAssertTrue(entry.waitForExistence(timeout: 12))
        entry.tap()
        try checkWrite(app, expected: "")
        XCTAssertTrue(element(app, "share.copyText").waitForExistence(timeout: 10))
        let code = element(app, "share.code")
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        let token = code.label
        guard token.wholeMatch(of: /₤DBG[1-9][0-9]*Share₤/) != nil else { throw Refused.unexpectedMaterial }
        let page = Page(app: app, token: token)
        XCTAssertEqual(element(app, "share.copy.text").label, page.fullText)
        XCTAssertEqual(element(app, "share.copyCode").label, "只复制淘口令")
        XCTAssertFalse(element(app, "share.localWechatOpened").exists)
        assertNoReceipt(app)
        try checkWrite(app, expected: "")
        return page
    }

    func checkLaunch(_ app: XCUIApplication) throws {
        let actual = try debugSimulator()
        let args = app.launchArguments
        try checkClipboardArguments(args)
        let required = ["-CouliFakeLoginServer", "-CouliFakeTradeLoggedIn", "-CouliFakeTradeNoExternal",
                        "-CouliFakeShareCopy"]
        guard actual == simulatorID, launchedApp === app, app.state == .runningForeground,
              let fixtureMode, required.allSatisfy({ flag in args.filter { $0 == flag }.count == 1 }),
              let flag = args.firstIndex(of: "-CouliFakeShareCopy"),
              args.indices.contains(flag + 1), args[flag + 1] == fixtureMode.rawValue else {
            throw Refused.mismatchedLaunch
        }
    }

    func checkWrite(_ app: XCUIApplication, expected: String) throws {
        try checkLaunch(app)
        try checkClipboardCounters(app)
        let id = "share.localCopyFixture"
        let matches = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id))
        let marker = matches.firstMatch
        guard marker.waitForExistence(timeout: 10), matches.count == 1, marker.identifier == id,
              marker.label == id else {
            throw Refused.missingLocalCopyFixture
        }
        if let value = marker.value {
            XCTAssertEqual(value as? String, expected, "核对内存替身收到的本次内容")
            guard value as? String == expected else { throw Refused.missingLocalCopyFixture }
        } else {
            XCTAssertTrue(expected.isEmpty, "内存替身没有记录本次写入")
            guard expected.isEmpty else { throw Refused.missingLocalCopyFixture }
        }
    }

    /// 复制只有这一个入口。控件就绪后再次核对标记，缺失时直接抛错，不能继续点按。
    func copy(_ item: CopyItem, in page: Page, edited: String? = nil) throws {
        let button = element(page.app, item.rawValue)
        guard UIWait.until("复制操作可达", ceiling: 8, {
            button.exists && button.isEnabled && button.isHittable && page.app.frame.contains(button.frame)
        }) else { throw Refused.unreachableControl(item.rawValue) }
        let expected = item == .token ? page.token : (edited ?? page.fullText)
        let source = item == .token ? "share.code" : "share.copy.text"
        guard pendingCopy == nil, button.identifier == item.rawValue,
              element(page.app, source).label == expected,
              !element(page.app, "share.receipt.back").exists,
              !element(page.app, "share.localWechatOpened").exists else {
            throw Refused.unexpectedMaterial
        }
        try checkWrite(page.app, expected: previousWrite)
        button.tap()
        pendingCopy = fixtureMode == .writeFailed ? nil : expected
    }

    func receipt(_ page: Page, expected: String, message: String, canOpen: Bool, shot: String) {
        let app = page.app
        XCTAssertEqual(pendingCopy, expected)
        let status = element(app, "share.receipt.message")
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        XCTAssertEqual(status.label, message)
        let preview = element(app, "share.receipt.preview")
        XCTAssertTrue(preview.exists)
        XCTAssertEqual(preview.label, expected)
        XCTAssertTrue(element(app, "share.receipt.back").exists)
        XCTAssertEqual(element(app, "share.receipt.back").label, "返回编辑")
        XCTAssertFalse(element(app, "share.localWechatOpened").exists)
        let action = element(app, "share.receipt.openWechat")
        if canOpen {
            XCTAssertTrue(action.exists)
            XCTAssertEqual(action.label, "打开微信")
            XCTAssertTrue(action.isEnabled)
        } else {
            XCTAssertFalse(action.exists)
            XCTAssertFalse(app.buttons["打开微信"].exists)
        }
        capture(app, shot)
    }

    /// 系统半屏可能遮住宿主的无障碍树。只允许本次已核验的复制产生一张凭条，用完即失效。
    func authorizeReceiptAction(_ app: XCUIApplication, button: XCUIElement, id: String) throws {
        try checkLaunch(app)
        guard let pendingCopy, let fixtureMode, fixtureMode != .writeFailed else { throw Refused.mismatchedReceipt }
        let message = switch fixtureMode {
        case .notInstalled: "未安装微信，可以复制后分享"
        case .disabled: "已复制"
        default: copied
        }
        let canOpen = message == copied
        let back = element(app, "share.receipt.back")
        let open = element(app, "share.receipt.openWechat")
        guard id == "share.receipt.back" || (canOpen && id == "share.receipt.openWechat")
            || (id == "share.receipt.close" && button.label == "关闭"),
            element(app, "share.receipt.message").label == message,
            element(app, "share.receipt.preview").label == pendingCopy,
            back.label == "返回编辑", open.exists == canOpen, !canOpen || open.label == "打开微信",
            button.identifier == id, button.isEnabled, button.isHittable, app.state == .runningForeground else {
            throw Refused.mismatchedReceipt
        }
        previousWrite = pendingCopy
        self.pendingCopy = nil
    }

    func receiptButton(_ app: XCUIApplication, _ id: String) throws -> XCUIElement {
        let button = element(app, id)
        let scroll = app.scrollViews.containing(.any, identifier: "share.receipt.preview").firstMatch
        for step in 0...6 {
            guard app.state == .runningForeground, element(app, "share.receipt.back").exists else { break }
            if button.exists, button.isEnabled, button.isHittable, app.frame.contains(button.frame) {
                if step > 0 {
                    capture(app, id + "-scrolled")
                }
                try authorizeReceiptAction(app, button: button, id: id)
                return button
            }
            guard step < 6 else { break }
            let area = scroll.exists ? scroll : element(app, "share.receipt.preview")
            guard area.exists, area.isHittable else { break }
            area.swipeUp(velocity: .slow)
        }
        capture(app, id + "-unreachable")
        throw Refused.unreachableControl(id)
    }

    func back(_ page: Page, written: String) throws {
        try receiptButton(page.app, "share.receipt.back").tap()
        try checkEditor(page, written: written, opened: false)
    }

    func open(_ page: Page, written: String) throws {
        try receiptButton(page.app, "share.receipt.openWechat").tap()
        try checkEditor(page, written: written, opened: true)
        capture(page.app, "local-wechat-opened")
    }

    func checkEditor(_ page: Page, written: String, opened: Bool) throws {
        let app = page.app
        XCTAssertTrue(element(app, "share.receipt.back").waitForNonExistence(timeout: 6))
        try checkWrite(app, expected: written)
        XCTAssertEqual(app.state, .runningForeground)
        let didOpen = element(app, "share.localWechatOpened")
        if opened {
            XCTAssertTrue(didOpen.waitForExistence(timeout: 5))
        } else {
            XCTAssertFalse(didOpen.exists)
        }
        assertNoReceipt(app)
        XCTAssertEqual(element(app, "share.code").label, page.token)
        UIWait.until("仍在可编辑的分享页", ceiling: 6) {
            self.element(app, "share.copyText").isHittable && self.element(app, "share.copyCode").isHittable
        }
    }

    func assertNoReceipt(_ app: XCUIApplication) {
        for id in ["message", "preview", "openWechat", "back", "close"] {
            XCTAssertFalse(element(app, "share.receipt." + id).exists, id)
        }
        XCTAssertFalse(app.buttons["打开微信"].exists)
    }

    func editText(_ page: Page) throws -> String {
        let app = page.app
        try inEditor(app, "share.copy.edit").tap()
        let editor = try inEditor(app, "share.copy.editor")
        let header = page.fullText.split(separator: "\n").prefix(4).joined(separator: "\n")
        let tail = page.fullText.split(separator: "\n").suffix(2).joined(separator: "\n")
        XCTAssertEqual(editor.value as? String, header)
        let insertion = "811223344"
        editor.tap()
        editor.typeText(insertion)
        let edited = try XCTUnwrap(editor.value as? String)
        XCTAssertTrue(edited.contains(insertion))
        XCTAssertEqual(edited.replacingOccurrences(of: insertion, with: ""), header)
        try inEditor(app, "share.copy.done").tap()
        let text = element(app, "share.copy.text")
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        let expected = edited + "\n" + tail
        XCTAssertEqual(text.label, expected)
        XCTAssertTrue(element(app, "share.copy.editedTag").exists)
        return expected
    }

    func inEditor(_ app: XCUIApplication, _ id: String) throws -> XCUIElement {
        let control = element(app, id)
        let named = element(app, "share.scroll")
        for step in 0...12 {
            if control.exists, control.isHittable, control.isEnabled {
                return control
            }
            guard step < 12 else { break }
            let scroll = named.exists ? named : app.scrollViews.containing(.any, identifier: id).firstMatch
            XCTAssertTrue(scroll.waitForExistence(timeout: 5))
            let upward = !control.exists || control.frame.midY > scroll.frame.midY
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: upward ? 0.72 : 0.28))
            let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: upward ? 0.28 : 0.72))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        capture(app, id + "-unreachable")
        throw Refused.unreachableControl(id)
    }
}

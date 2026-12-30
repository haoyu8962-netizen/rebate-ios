import UIKit
import XCTest

/// 剪贴板识别冒烟（APP-07 brief §2.11、§3 iOS）：Debug 包 + 本机假服务（`-CouliFakeLoginServer`，parse 在本机回答）+ 计数
/// （`-CouliClipboardDiagnostics`：探测、parse 请求、App 写系统剪贴板的次数，不含内容）。测试进程往系统剪贴板写样例数据，模拟别的 App
/// 复制（演示链接与邀请码，没有个人信息）。断言：命中出提示条、点击前 0 次请求、点系统粘贴控件后恰好 1 次并打开详情、全程 App 写入次数为 0、
/// 系统剪贴板 changeCount 前后不变、从不出现系统「允许粘贴」弹窗；内容没变不再提示；敏感页（Login）回前台不读、返回首页不补出；游客粘贴
/// 邀请内容出邀请提示条、确认后提示条消失并留在首页、不发请求（G19）。设置 TEST_RUNNER_COULI_SHOT_DIR 时另跑截图用例。
@MainActor
final class ClipboardSmokeTests: XCTestCase {
    // #24 test-change：同一模拟器跨用例保留 24 小时提示记录。每次用例独立，同一次内原文固定，不重置去重账本。
    private let sampleLink = "【淘宝】全脂纯牛奶 https://e.tb.cn/h.Demo01?tk=Sample 「全脂纯牛奶 250ml」 复制这段话打开 \(UUID().uuidString)"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = [], clip: String?) -> XCUIApplication {
        let app = XCUIApplication()
        app.terminate()
        if let clip {
            UIPasteboard.general.string = clip
        }
        app.launchArguments += [
            "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
            "-CouliHideDebugInfo", "1", "-CouliClipboardDiagnostics",
        ] + extra
        app.launch()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30), "没有进入 Tab 外壳")
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func diagnostics(_ app: XCUIApplication) -> String {
        let label = element(app, "clipboard.debug")
        XCTAssertTrue(label.waitForExistence(timeout: 5), "没有剪贴板计数")
        return label.label
    }

    /// 计数段 `detect=… parse=… writes=…`（去掉 ` last=` 及其后的最近判定，FU-IOS-CLIP-DIAG-REASON）。
    private func counts(_ text: String) -> String {
        text.components(separatedBy: " last=")[0]
    }

    /// 系统「允许粘贴」弹窗一次都不出（brief §3 iOS）：App 内与 springboard 上都没有。
    private func assertNoPasteAlert(_ app: XCUIApplication, _ step: String) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for owner in [app, springboard] {
            XCTAssertEqual(owner.alerts.count, 0, "\(step)：出现了系统弹窗")
            for title in ["允许粘贴", "Allow Paste", "不允许粘贴", "Don’t Allow Paste"] {
                XCTAssertFalse(owner.buttons[title].exists, "\(step)：出现了系统粘贴授权弹窗")
            }
        }
    }

    private func backgroundAndReturn(_ app: XCUIApplication, clip: String? = nil) {
        XCUIDevice.shared.press(.home)
        if let clip {
            UIPasteboard.general.string = clip
        }
        sleep(1)
        app.activate()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 10) || element(app, "login.page").exists)
    }

    func testPromptThenTapUploadsOnceWithoutWritesOrPasteAlert() {
        let app = launch(clip: sampleLink)
        let changeCount = UIPasteboard.general.changeCount
        XCTAssertTrue(element(app, "clipboard.prompt").waitForExistence(timeout: 10), "命中链接没有出提示条")
        assertNoPasteAlert(app, "出提示条")
        XCTAssertTrue(diagnostics(app).contains("parse=0"), "点击前不发请求：\(diagnostics(app))")
        // 点提示条里的系统粘贴控件（UIPasteControl）：用户点了才交回正文，不出系统「允许粘贴」弹窗
        element(app, "clipboard.prompt.paste").tap()
        XCTAssertTrue(element(app, "product.buy").waitForExistence(timeout: 15), "点击后没有打开详情")
        assertNoPasteAlert(app, "点系统粘贴控件")
        let counts = diagnostics(app)
        XCTAssertTrue(counts.contains("parse=1"), "点击后恰好 1 次请求：\(counts)")
        XCTAssertTrue(counts.contains("writes=0"), "全程不写系统剪贴板：\(counts)")
        XCTAssertEqual(UIPasteboard.general.changeCount, changeCount, "系统剪贴板前后不变（e）")
    }

    func testSameContentNotPromptedAgainAndRefocusDoesNotRead() {
        let app = launch(clip: sampleLink + " 第二次")
        let prompt = element(app, "clipboard.prompt")
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        element(app, "clipboard.prompt.close").tap()
        backgroundAndReturn(app)
        sleep(1)
        XCTAssertFalse(prompt.exists, "剪贴板内容没变：不再提示（c）")
        XCTAssertTrue(diagnostics(app).contains("detect=1"), "没变化不再探测：\(diagnostics(app))")
        assertNoPasteAlert(app, "回前台")
    }

    func testSensitiveLoginPageDoesNotReadAndNoCatchUp() {
        let app = launch(clip: nil)
        ShellTabBar.tap(app, "订单")
        XCTAssertTrue(element(app, "login.page").waitForExistence(timeout: 10), "没有进登录页")
        let before = diagnostics(app)
        backgroundAndReturn(app, clip: sampleLink + " 登录页")
        XCTAssertTrue(element(app, "login.page").waitForExistence(timeout: 5))
        XCTAssertEqual(counts(diagnostics(app)), counts(before), "停在 Login 回前台不读（d）")
        // 回前台的判定在 scenePhase 处理里，可能晚于这次取快照：显式等到记下本次结果（不重试、不放宽）
        UIWait.until("Login 是敏感页：\(diagnostics(app))", ceiling: 5) {
            element(app, "clipboard.debug").label.contains("last=foreground_after_background:sensitive")
        }
        element(app, "login.close").tap()
        sleep(1)
        XCTAssertFalse(element(app, "clipboard.prompt").exists, "返回首页不补出")
        XCTAssertEqual(counts(diagnostics(app)), counts(before))
        assertNoPasteAlert(app, "敏感页")
    }

    func testGuestInviteFromHomeCardStaysHomeWithoutLoginOrRequest() {
        let invite = "好友邀请你一起省钱，邀请码 K7M3QX  \(UUID().uuidString)"
        let app = launch(clip: invite)
        sleep(1)
        XCTAssertFalse(element(app, "clipboard.prompt").exists, "只有纯邀请码、没有链接时不自动提示（G07）")
        HomeLookupAction.submitPaste(app)
        XCTAssertTrue(element(app, "clipboard.invitePrompt").waitForExistence(timeout: 10), "游客粘贴邀请内容没有出邀请提示条")
        XCTAssertTrue(app.buttons["绑定邀请人"].exists, "邀请条按钮读屏名（三端统一「绑定邀请人」）")
        element(app, "clipboard.invite.confirm").tap()
        XCTAssertTrue(element(app, "clipboard.invitePrompt").waitForNonExistence(timeout: 10), "确认后邀请提示条应消失")
        XCTAssertTrue(element(app, "lookup.open").isHittable, "确认后仍在首页")
        XCTAssertFalse(element(app, "login.page").exists, "G19：确认邀请不打开登录页")
        XCTAssertTrue(diagnostics(app).contains("parse=0"), "游客确认只记录待绑定码、不上传：\(diagnostics(app))")
        HomeLookupAction.submitPaste(app)
        XCTAssertFalse(element(app, "clipboard.invitePrompt").waitForExistence(timeout: 2), "同一邀请不重复弹出")
        XCTAssertTrue(diagnostics(app).contains("parse=0"))
        assertNoPasteAlert(app, "邀请")
    }
}

extension ClipboardSmokeTests {
    private func automatic(_ result: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.terminate()
        app.launchArguments += [
            "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
            "-CouliHideDebugInfo", "1", "-CouliClipboardDiagnostics",
            "-CouliClipboardSwitchReset", "1", "-CouliClipboardImportFixture", result,
            "-CouliClipboardImportCase", UUID().uuidString,
        ]
        app.launch()
        return app
    }

    func testAutomaticProductOnlyShowsCardAndNeverOpensDetail() {
        let app = automatic("product")
        XCTAssertTrue(element(app, "clipboard.cardList").waitForExistence(timeout: 25))
        XCTAssertTrue(element(app, "clipboard.card.0").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "clipboard.prompt").exists)
        XCTAssertFalse(element(app, "product.detail").exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "automatic-product"
        shot.lifetime = .keepAlways
        add(shot)
        // #24 test-change：下滑关闭不能打开详情。同一链接在重启后仍被自动任务去重。
        let close = element(app, "clipboard.cards.close")
        XCTAssertTrue(close.isHittable)
        let start = close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96))
        start.press(forDuration: 0.12, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(element(app, "clipboard.cardList").waitForNonExistence(timeout: 6))
        XCTAssertTrue(element(app, "home.search").isHittable)
        XCTAssertEqual(counts(diagnostics(app)), "detect=0 parse=1 writes=0")
        relaunchWithSameSample(app, prompt: "clipboard.cardList")
    }

    private func relaunchWithSameSample(_ app: XCUIApplication, prompt: String) {
        app.terminate()
        app.launch()
        XCTAssertTrue(element(app, "home.search").waitForExistence(timeout: 20))
        XCTAssertFalse(element(app, prompt).waitForExistence(timeout: 3))
        XCTAssertEqual(counts(diagnostics(app)), "detect=0 parse=0 writes=0")
        XCTAssertFalse(element(app, "product.detail").exists)
    }

    func testAutomaticInviteAsksBeforeBinding() {
        let app = automatic("invite")
        XCTAssertTrue(element(app, "clipboard.invitePrompt").waitForExistence(timeout: 25))
        XCTAssertTrue(element(app, "clipboard.invite.confirm").exists)
        XCTAssertEqual(counts(diagnostics(app)), "detect=0 parse=0 writes=0")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "automatic-invite"
        shot.lifetime = .keepAlways
        add(shot)
        relaunchWithSameSample(app, prompt: "clipboard.invitePrompt")
    }

    func testUnavailableAutomaticReadLeavesHomeUsable() {
        let app = automatic("unavailable")
        XCTAssertTrue(element(app, "home.search").waitForExistence(timeout: 25))
        XCTAssertFalse(element(app, "clipboard.prompt").exists)
        XCTAssertFalse(element(app, "clipboard.cardList").exists)
        XCTAssertEqual(counts(diagnostics(app)), "detect=0 parse=0 writes=0")
        element(app, "home.search").tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10))
    }
}

/// 通过真实控件点击，检查打开半屏不会自动填入或提交。
@MainActor
enum HomeLookupAction {
    static func submitPaste(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        let open = element("lookup.open")
        XCTAssertTrue(open.waitForExistence(timeout: 10), file: file, line: line)
        XCTAssertFalse(element("clipboard.homeCard.paste").exists, file: file, line: line)
        open.tap()
        let paste = element("lookup.paste")
        let submit = element("lookup.submit")
        XCTAssertTrue(paste.waitForExistence(timeout: 10), file: file, line: line)
        XCTAssertFalse(submit.isEnabled, file: file, line: line)
        if !paste.isHittable {
            element("lookup.input").swipeUp()
        }
        paste.tap()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: submit)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, file: file, line: line)
        submit.tap()
    }
}

extension ClipboardSmokeTests {
    func testLookupDragClearsOnlyUnsubmittedDraftAndDoesNotReadAgain() {
        let app = launch(clip: "「纯牛奶」")
        defer { app.terminate() }
        let open = element(app, "lookup.open")
        let submit = element(app, "lookup.submit")
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let paste = element(app, "lookup.paste")
        XCTAssertTrue(paste.waitForExistence(timeout: 8))
        XCTAssertFalse(submit.isEnabled)
        paste.tap()
        UIWait.until("粘贴只填入草稿") { submit.isEnabled }
        let bar = app.navigationBars["查返利"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97))
        start.press(forDuration: 0.12, thenDragTo: bottom, withVelocity: .fast, thenHoldForDuration: 0)
        UIWait.until("主动下滑放弃草稿", ceiling: 6) { !submit.exists && open.isHittable }
        XCTAssertTrue(diagnostics(app).contains("parse=0"))
        open.tap()
        XCTAssertTrue(submit.waitForExistence(timeout: 8))
        XCTAssertFalse(submit.isEnabled)
        XCTAssertFalse(element(app, "lookup.clear").exists)
        element(app, "lookup.close").tap()
        UIWait.until("可再次关闭") { !submit.exists && open.isHittable }
        XCTAssertTrue(diagnostics(app).contains("parse=0"))
    }

    func testLookupRetainsSingleQuoteReturningFromProductWithoutSendingAgain() {
        let app = launch(clip: "手动粘贴")
        defer { app.terminate() }
        UIPasteboard.general.string = sampleLink
        HomeLookupAction.submitPaste(app)
        let detail = element(app, "lookup.view")
        XCTAssertTrue(detail.waitForExistence(timeout: 15))
        detail.tap()
        XCTAssertTrue(element(app, "product.buy").waitForExistence(timeout: 15))
        XCTAssertFalse(element(app, "lookup.input").exists)
        app.productBack.tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "lookup.result.0").waitForExistence(timeout: 8))
        element(app, "lookup.close").tap()
        UIWait.until("回到首页") { !detail.exists && self.element(app, "lookup.open").isHittable }
        XCTAssertTrue(diagnostics(app).contains("parse=1"))
        assertNoPasteAlert(app, "手动粘贴查看详情再返回")
    }
}

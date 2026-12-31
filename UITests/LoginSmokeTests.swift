import UIKit
import XCTest

/// 冒烟（APP-05a 验收 5.2）：Debug 包 + 本机假服务（`-CouliFakeLoginServer`，URLProtocol 桩，不连任何地址）。
/// 游客点「订单」→ Login → 不勾协议点【获取验证码】→ 确认框 →【同意并获取验证码】→ 发码 → 输入验证码 → 登录成功 → 回到
/// OrderList（pending_action）→ 设置【退出登录】→ 游客，再点「订单」又要登录。顺带核对 A11yHitLogin 的命中区与
/// A11yFocusLogin 的阅读顺序。设置环境变量 TEST_RUNNER_COULI_SHOT_DIR 时另把截图写到该目录，并跑设计稿比对的截图用例。
@MainActor
final class LoginSmokeTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    func launch(_ extra: [String] = [], hideDebug: Bool = true, waitShell: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1"]
        if hideDebug {
            app.launchArguments += ["-CouliHideDebugInfo", "1"]
        }
        app.launchArguments += extra
        app.launch()
        if waitShell {
            XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30), "没有进入 Tab 外壳")
        }
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    func openLoginFromOrders(_ app: XCUIApplication) {
        ShellTabBar.tap(app, "订单")
        XCTAssertTrue(element(app, "login.page").waitForExistence(timeout: 10), "游客点订单没有进登录页")
    }

    private func typePhone(_ app: XCUIApplication, _ phone: String) {
        let field = app.textFields["login.phone"]
        field.tap()
        field.typeText(phone)
    }

    /// 勾选协议后发码，进验证码步。
    func reachCodeStep(_ app: XCUIApplication, phone: String = "13800005678", checkLayout: Bool = false) {
        typePhone(app, phone)
        let agreement = element(app, "login.agreeCheckbox")
        let getCode = app.buttons["login.getCode"]
        if checkLayout {
            save(app, "LoginBeforeCheck")
            XCTAssertTrue(agreement.isHittable)
            XCTAssertLessThanOrEqual(agreement.frame.maxY, getCode.frame.minY,
                                     "手机号输入时遮住协议勾选框，勾选框 \(agreement.frame)，发码 \(getCode.frame)")
        }
        agreement.tap()
        XCTAssertTrue(agreement.isSelected, "勾选协议后应保留勾选状态")
        app.buttons["login.getCode"].tap()
        guard element(app, "login.codeTitle").waitForExistence(timeout: 10) else {
            save(app, "LoginCodeUnavailable")
            return XCTFail("没有进验证码步")
        }
    }

    func typeCode(_ app: XCUIApplication, _ code: String) {
        let field = app.textFields["login.code"]
        field.tap()
        field.typeText(code)
    }

    func testCodeDigitsStayInOneFieldAndDoneOnlyDismissesKeyboard() {
        let app = launch()
        openLoginFromOrders(app)
        reachCodeStep(app, checkLayout: true)
        let code = app.textFields["login.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 8))
        code.tap()
        code.typeText("48291")
        XCTAssertEqual(code.value as? String, "48291")
        code.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(code.value as? String, "4829")
        let done = app.buttons["input.keyboard.done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 6))
        done.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(code.exists)
        XCTAssertEqual(code.value as? String, "4829")
        XCTAssertEqual(app.textFields.matching(identifier: "login.code").count, 1)
        code.tap()
        code.typeText("13")
        XCTAssertTrue(element(app, "orders.findEntry").waitForExistence(timeout: 10))
        XCTAssertTrue(code.waitForNonExistence(timeout: 8))
    }

    func testSmokeLoginResumesPendingAndLogout() {
        let app = launch(hideDebug: false)
        openLoginFromOrders(app)
        checkHitTargetsAndOrder(app)
        save(app, "Login")
        typePhone(app, "13800005678")
        app.buttons["login.getCode"].tap()
        // 未勾选：LoginAgreeConfirm，正文里两个协议链接可单独聚焦、命中区不小于 44pt（共性 8）。
        let confirmLink = element(app, "login.confirm.agreement")
        XCTAssertTrue(confirmLink.waitForExistence(timeout: 5), "未勾选时没有弹确认框")
        XCTAssertGreaterThanOrEqual(confirmLink.frame.height - 8, 43.5)
        XCTAssertGreaterThanOrEqual(element(app, "login.confirm.privacy").frame.height - 8, 43.5)
        save(app, "LoginAgreeConfirm")
        app.buttons["同意并获取验证码"].tap()
        XCTAssertTrue(element(app, "login.codeTitle").waitForExistence(timeout: 10), "同意后没有发码进验证码步")
        XCTAssertTrue(element(app, "login.countdown").waitForExistence(timeout: 3), "发码后没有倒计时")
        save(app, "LoginCode-empty")
        XCTAssertFalse(element(app, "login.agreeCheckbox").exists)
        XCTAssertFalse(element(app, "login.submit").exists)
        XCTAssertTrue(element(app, "login.codeHelp").exists)
        typeCode(app, "48291")
        XCTAssertTrue(element(app, "login.code").exists, "不足六位不提交")
        save(app, "LoginCode-partial")
        app.textFields["login.code"].typeText("3")
        // APP-08 起 OrderList 是真实的订单页（不再是占位页）：以订单页右上常驻的「未跟单？去找回」为准
        XCTAssertTrue(element(app, "orders.findEntry").waitForExistence(timeout: 10), "登录后没有回到原意图 OrderList")
        // 订单页在登录页下面早已存在：等登录页的关闭动画结束再断言（rule-gaps I23，负载高时关闭动画慢）
        XCTAssertTrue(element(app, "login.page").waitForNonExistence(timeout: 10), "登录页已关闭")
        save(app, "Login-success-resumed-pending")

        // 登出：设置占位页（调试面板入口；「我的」是占位页）。
        ShellTabBar.tap(app, "首页")
        app.buttons["root.debugPanelButton"].tap()
        let session = element(app, "debug.login.session")
        for _ in 0..<6 where !session.exists {
            app.swipeUp()
        }
        XCTAssertTrue(session.waitForExistence(timeout: 5))
        XCTAssertEqual(element(app, "debug.login.session").label, "session: logged in")
        app.buttons["debug.settings"].tap()
        XCTAssertTrue(app.buttons["settings.logout"].waitForExistence(timeout: 10))
        save(app, "Settings-logged-in")
        app.buttons["settings.logout"].tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "退出登录")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        save(app, "Settings-logout-confirm")
        confirm.tap()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["settings.logout"].waitForExistence(timeout: 2), "退出后不再显示退出登录")
        save(app, "Logout-back-to-guest")
        openLoginFromOrders(app)
        XCTAssertTrue(element(app, "login.previous.sms").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "login.previous.apple").exists)
        XCTAssertFalse(element(app, "login.previous.wechat").exists)
        save(app, "Logout-orders-requires-login")
    }

    /// A11yHitLogin（共性 6）：协议复选框单元与两个协议链接各自不小于 44pt，互不重叠；A11yFocusLogin：阅读顺序。
    private func checkHitTargetsAndOrder(_ app: XCUIApplication) {
        // 读屏框含焦点环外扩（focus.offset + focus.width，共 4pt）；命中区按去掉外扩后的框核对。
        let ring: CGFloat = 4
        let box = element(app, "login.agreeCheckbox").frame.insetBy(dx: ring, dy: ring)
        let agreement = element(app, "login.link.agreement").frame.insetBy(dx: ring, dy: ring)
        let privacy = element(app, "login.link.privacy").frame.insetBy(dx: ring, dy: ring)
        for frame in [box, agreement, privacy] {
            XCTAssertGreaterThanOrEqual(frame.height, 43.5, "\(frame)")
            XCTAssertGreaterThanOrEqual(frame.width, 43.5, "\(frame)")
        }
        XCTAssertFalse(box.intersects(agreement.insetBy(dx: 0.5, dy: 0.5)), "\(box) \(agreement)")
        XCTAssertFalse(agreement.intersects(privacy.insetBy(dx: 0.5, dy: 0.5)), "\(agreement) \(privacy)")
        // 读屏顺序：关闭 → 标题 → 手机号 → 复选框 → 用户协议 → 隐私政策 → 获取验证码 → 登录遇到问题。
        XCTAssertFalse(element(app, "login.settings").exists)
        XCTAssertFalse(element(app, "login.inviteEntry").exists)
        let order = ["login.close", "login.title", "login.phone", "login.agreeCheckbox",
                     "login.link.agreement", "login.link.privacy", "login.getCode", "login.help"]
        let frames = order.map { element(app, $0).frame }
        for index in 1..<frames.count {
            let previous = frames[index - 1]
            let current = frames[index]
            let sameRow = abs(previous.midY - current.midY) < 12
            XCTAssertTrue(sameRow ? current.minX > previous.minX : current.minY >= previous.minY - 1,
                          "\(order[index - 1]) 应在 \(order[index]) 之前")
        }
    }

    // MARK: - 设计稿比对截图（只在给了截图目录时运行）

    private func requireShots() throws {
        guard let dir = ProcessInfo.processInfo.environment["COULI_SHOT_DIR"], !dir.isEmpty else {
            throw XCTSkip("只在设置 TEST_RUNNER_COULI_SHOT_DIR 时截图")
        }
    }
}

extension LoginSmokeTests {
    func testShotsCodeErrorsAndDialogs() throws {
        try requireShots()
        let app = launch()
        openLoginFromOrders(app)
        XCTAssertFalse(element(app, "login.inviteEntry").exists)
        reachCodeStep(app)
        typeCode(app, "200020")
        XCTAssertTrue(element(app, "login.codeError").waitForExistence(timeout: 10))
        save(app, "LoginCode-wrong-code")
        typeCode(app, "444444")
        XCTAssertTrue(app.buttons["联系客服申诉"].waitForExistence(timeout: 10))
        save(app, "LoginCodeBlocked")
        app.buttons["知道了"].tap()
        XCTAssertTrue(element(app, "login.codeNotice").waitForExistence(timeout: 5))
        app.terminate()
        let next = launch()
        openLoginFromOrders(next)
        reachCodeStep(next)
        typeCode(next, "100070")
        XCTAssertTrue(next.buttons["联系客服"].waitForExistence(timeout: 10))
        save(next, "LoginDeletionProcessing")
    }

    /// APP-17c：登录只提交游客确认过的待绑定码。用查返利半屏的系统控件，避免手填框掩盖丢码。
    private func prepareInviteLogin(_ invite: String) -> XCUIApplication {
        // 应用等账号资料超过 5 秒会按设计跳过填写邀请码页；模拟器卡顿时会误触发，这里调长到 60 秒。
        let app = launch(["-CouliFakeMe", "me=backfill", "-CouliUITestRegistrationProfileWaitSec", "60"])
        // #24 test-change：原文按 BR-INV-04 跨启动去重 24 小时。每次独立粘贴使用新样例，邀请码保持不变。
        UIPasteboard.general.string = "好友邀请你一起省钱，邀请码 \(invite)  \(UUID().uuidString)"
        HomeLookupAction.submitPaste(app)
        let prompt = element(app, "clipboard.invitePrompt")
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        element(app, "clipboard.invite.confirm").tap()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 10))
        XCTAssertFalse(element(app, "login.page").waitForExistence(timeout: 2), "确认后不自动进登录页")
        openLoginFromOrders(app)
        XCTAssertTrue(element(app, "login.pendingInvite").label.contains(invite))
        reachCodeStep(app)
        save(app, "LoginCodeBeforeInviteBind")
        typeCode(app, "482913")
        return app
    }

    func testShotsInviteBoundAndFailed() throws {
        try requireShots()
        var app = prepareInviteLogin("K7M2QX")
        // 轻提示约 2 秒后消失，waitForExistence 约 1 秒后才查第一次，慢机器会错过；改为立即每 0.2 秒查一次。
        UIWait.until("登录必须实际带码并绑定成功", ceiling: 5) { app.staticTexts["已绑定邀请人"].exists }
        save(app, "LoginInviteBound")
        XCTAssertTrue(element(app, "login.page").waitForNonExistence(timeout: 10))
        app.terminate()
        // 格式合法、在本机假服务中无效的码才能走到服务端拒绝绑定的分支。
        app = prepareInviteLogin("K7M4QX")
        XCTAssertTrue(element(app, "invite.backfill.input").waitForExistence(timeout: 10))
        save(app, "LoginInviteFailed")
    }

    func testShotsRateLimitAndSessionExpired() throws {
        try requireShots()
        var app = launch()
        openLoginFromOrders(app)
        typePhone(app, "13900000000")
        element(app, "login.agreeCheckbox").tap()
        app.buttons["login.getCode"].tap()
        sleep(1)
        XCTAssertFalse(app.buttons["login.getCode"].isEnabled, "42901 按 Retry-After 禁用发码入口")
        save(app, "Login-rate-limited-42901")
        app.terminate()
        app = launch(hideDebug: false)
        app.buttons["root.debugPanelButton"].tap()
        let expired = app.buttons["debug.login.expired"]
        for _ in 0..<6 where !expired.exists {
            app.swipeUp()
        }
        expired.tap()
        XCTAssertTrue(element(app, "login.page").waitForExistence(timeout: 10))
        save(app, "LoginSessionExpired")
    }

    func testShotsRestrictedLoginFromForceUpdate() throws {
        try requireShots()
        let app = launch(["-CouliUpdateScenario", "force"], waitShell: false)
        XCTAssertTrue(app.buttons["update.force.deleteAccount"].waitForExistence(timeout: 30))
        app.buttons["update.force.deleteAccount"].tap()
        XCTAssertTrue(element(app, "login.page").waitForExistence(timeout: 10))
        save(app, "Login-restricted-from-force-update")
        reachCodeStep(app)
        save(app, "LoginCode-restricted")
        typeCode(app, "104050")
        XCTAssertTrue(app.buttons["update.force.deleteAccount"].waitForExistence(timeout: 10), "10405 回到强更页")
        XCTAssertFalse(element(app, "login.page").exists)
        save(app, "Login-restricted-no-account")
        app.terminate()
        let reset = XCUIApplication()
        reset.launchArguments += ["-CouliUpdateReset", "1"]
        reset.launch()
        reset.terminate()
    }

    func testShotsLargeTextNarrowAndKeyboard() throws {
        try requireShots()
        for (size, name) in [("UICTContentSizeCategoryXXXL", "AdaptLargeTextLogin"),
                             ("UICTContentSizeCategoryAccessibilityL", "AdaptLargeText200Login")] {
            let app = launch(["-UIPreferredContentSizeCategoryName", size])
            openLoginFromOrders(app)
            save(app, name)
            typePhone(app, "13800005678")
            app.buttons["login.getCode"].tap()
            XCTAssertTrue(element(app, "login.confirm.agreement").waitForExistence(timeout: 5))
            save(app, name + "AgreeConfirm")
            app.buttons["同意并获取验证码"].tap()
            XCTAssertTrue(element(app, "login.codeTitle").waitForExistence(timeout: 10))
            typeCode(app, "48291")
            save(app, name.replacingOccurrences(of: "Login", with: "LoginCode"))
            app.terminate()
        }
        for (extra, suffix) in [([String](), ""), (["-UIPreferredContentSizeCategoryName",
                                                    "UICTContentSizeCategoryAccessibilityL"], "-200")] {
            let app = launch(["-CouliDebugLayoutWidth", "320"] + extra)
            openLoginFromOrders(app)
            save(app, "AdaptNarrow320\(suffix)-Login")
            typePhone(app, "13800005678")
            app.buttons["login.getCode"].tap()
            XCTAssertTrue(element(app, "login.confirm.agreement").waitForExistence(timeout: 5))
            save(app, "AdaptNarrow320\(suffix)-LoginAgreeConfirm")
            app.buttons["同意并获取验证码"].tap()
            XCTAssertTrue(element(app, "login.codeTitle").waitForExistence(timeout: 10))
            typeCode(app, "48291")
            save(app, "AdaptNarrow320\(suffix)-LoginCode")
            app.terminate()
        }
        let app = launch()
        openLoginFromOrders(app)
        app.textFields["login.phone"].tap()
        save(app, "Login-keyboard")
        reachCodeStep(app)
        app.textFields["login.code"].tap()
        save(app, "AdaptKeyboardLoginCode")
    }

    private func save(_ app: XCUIApplication, _ name: String) {
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["COULI_SHOT_DIR"], !dir.isEmpty {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}

extension LoginSmokeTests {
    private func newAccount() -> XCUIApplication {
        // 应用等账号资料超过 5 秒会按设计跳过填写邀请码页；模拟器卡顿时会误触发，这里调长到 60 秒。
        let app = launch(["-CouliFakeMe", "me=backfill", "-CouliUITestRegistrationProfileWaitSec", "60"])
        openLoginFromOrders(app)
        reachCodeStep(app)
        typeCode(app, "482913")
        XCTAssertTrue(element(app, "invite.backfill.input").waitForExistence(timeout: 12))
        XCTAssertTrue(element(app, "invite.backfill.optional").exists)
        XCTAssertFalse(element(app, "orders.findEntry").exists)
        return app
    }

    func testNewAccountMaySkipInvite() {
        let app = newAccount()
        app.buttons["invite.backfill.skip"].tap()
        XCTAssertTrue(element(app, "orders.findEntry").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "invite.backfill.input").waitForNonExistence(timeout: 5))
    }

    func testNewAccountConfirmsInviteAndReturns() {
        let app = newAccount()
        let field = app.textFields["invite.backfill.input"]
        let confirm = app.buttons["invite.backfill.submit"]
        XCTAssertFalse(confirm.isEnabled)
        field.tap()
        field.typeText("K7M2QX")
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()
        XCTAssertTrue(element(app, "orders.findEntry").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "invite.backfill.input").waitForNonExistence(timeout: 5))
    }
}

extension LoginSmokeTests {
    func testFailedCodeClearsAndKeyboardRetriesWithoutSubmitButton() {
        let app = launch()
        openLoginFromOrders(app)
        reachCodeStep(app)
        typeCode(app, "200020")
        XCTAssertTrue(element(app, "login.codeError").waitForExistence(timeout: 10))
        let code = app.textFields["login.code"]
        XCTAssertNotEqual(code.value as? String, "200020")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        code.typeText("482913")
        XCTAssertTrue(element(app, "orders.findEntry").waitForExistence(timeout: 10))
    }
}

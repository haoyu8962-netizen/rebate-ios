import XCTest

/// APP-05b 冒烟与设计稿比对截图（Debug 包 + 本机假服务 `-CouliFakeLoginServer`，假微信 / Apple 适配器 DebugFakeOAuth，不调任何 SDK、
/// 不连任何地址）：游客点「订单」→ Login 的第三方区 → 未勾协议点微信 → 确认框 → 第三方新号 → LoginBindPhoneGuide →【去绑定】→
/// BindPhone 发码、绑定 → 恢复「订单」。截图用例只在设置 TEST_RUNNER_COULI_SHOT_DIR 时运行（NATIVE/APP-05b/shots/ios/）。
@MainActor
final class OAuthBindPhoneSmokeTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
                                "-CouliHideDebugInfo", "1"]
        app.launchArguments += extra
        app.launch()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30), "没有进入 Tab 外壳")
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func openLogin(_ app: XCUIApplication) {
        ShellTabBar.tap(app, "订单")
        XCTAssertTrue(element(app, "login.page").waitForExistence(timeout: 10), "游客点订单没有进登录页")
    }

    private func reveal(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        let target = element(app, id)
        var found = target.waitForExistence(timeout: 5)
        let screen = app.windows.firstMatch.frame
        for _ in 0..<4 where !found || !target.isHittable || !screen.contains(target.frame) {
            app.swipeUp()
            found = target.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(found, "没有 \(id)")
        return target
    }

    /// 点微信 → 确认框同意 → 引导出现。
    private func wechatToGuide(_ app: XCUIApplication, shots: Bool = false) {
        openLogin(app)
        let wechat = reveal(app, "login.wechat")
        if shots {
            save(app, "Login-wechat")
        }
        wechat.tap()
        XCTAssertTrue(element(app, "login.confirm.agreement").waitForExistence(timeout: 5), "未勾选时没有弹确认框")
        if shots {
            save(app, "Login-wechat-agree-confirm")
        }
        app.buttons["同意并登录"].tap()
        XCTAssertTrue(app.buttons["去绑定"].waitForExistence(timeout: 10), "第三方新号没有弹绑手机引导")
        XCTAssertTrue(element(app, "login.page").waitForNonExistence(timeout: 10), "登录页已关闭")
    }

    private func toBindPhone(_ app: XCUIApplication) {
        let bind = app.buttons["去绑定"]
        XCTAssertTrue(bind.waitForExistence(timeout: 10))
        if !bind.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(bind.isHittable)
        bind.tap()
        XCTAssertTrue(element(app, "bindPhone.page").waitForExistence(timeout: 10), "没有进绑手机页")
    }

    /// 通过真实按钮发码，键盘未自动弹起不得用补点验证码框绕过。
    @discardableResult
    private func send(_ app: XCUIApplication, phone: String, raw: String? = nil) -> Bool {
        let flow = BindPhoneTestUI(app: app)
        guard flow.reveal(flow.phone) else { return false }
        flow.assertPhoneStep()
        XCTAssertFalse(flow.send.isEnabled)
        guard flow.enterPhone(phone, typing: raw), flow.requireVisible(flow.send, "获取验证码") else { return false }
        flow.send.tap()
        return flow.checkCodeStep(for: phone)
    }

    /// 表单只接收一个原生输入框的六位码。五位不提交，最后一位触发，绝不补按【绑定】。
    private func enterCode(_ app: XCUIApplication, _ digits: String) {
        let flow = BindPhoneTestUI(app: app)
        let field = flow.code
        XCTAssertTrue(flow.keyboard.waitForExistence(timeout: 5))
        XCTAssertTrue(field.isEnabled)
        XCTAssertTrue(isEmpty(field), "输入新码前不得复用旧验证码")
        let prefix = String(digits.prefix(5))
        field.typeText(prefix)
        XCTAssertEqual(field.value as? String, prefix)
        XCTAssertFalse(element(app, "bindPhone.checking").exists)
        XCTAssertFalse(app.buttons["bindPhone.submit"].exists)
        XCTAssertFalse(app.buttons["并入"].exists)
        field.typeText(String(digits.suffix(1)))
    }

    private func isEmpty(_ field: XCUIElement) -> Bool {
        field.exists && (field.value == nil || field.value as? String == "")
    }

    private func fill(_ app: XCUIApplication, phone: String, code: String = "123456") {
        guard send(app, phone: phone) else { return }
        enterCode(app, code)
    }

    // MARK: - 冒烟（verify.sh 每次都跑）

    func testSmokeWechatNewUserBindPhoneResumesOrders() {
        let app = launch()
        wechatToGuide(app)
        toBindPhone(app)
        // 第六位自动绑定，不能靠再次点击主按钮补交。
        fill(app, phone: "13800138000")
        XCTAssertTrue(element(app, "orders.findEntry").waitForExistence(timeout: 10), "绑定后没有恢复「订单」")
        XCTAssertTrue(element(app, "bindPhone.page").waitForNonExistence(timeout: 10), "绑手机页已出栈")
    }

    /// 320 宽 + 200%，收起键盘后完整显示本机号码。再次聚焦可以从清除按钮边缘实际清空。
    func testNarrowLargeTextPhoneClearOnlyWhenFocused() {
        let app = launch(["-CouliDebugLayoutWidth", "320",
                          "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        wechatToGuide(app)
        toBindPhone(app)
        let flow = BindPhoneTestUI(app: app)
        guard flow.reveal(flow.phone), flow.enterPhone("13800005678", typing: "+86 138-0000-5678") else { return }
        let clear = app.buttons["bindPhone.phoneClear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5), "聚焦且非空：显示清除按钮")
        XCTAssertFalse(app.staticTexts["+86"].exists)
        flow.done.tap()
        XCTAssertTrue(flow.keyboard.waitForNonExistence(timeout: 5))
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5), "未聚焦：不显示清除按钮")
        XCTAssertEqual(flow.phone.value as? String, "13800005678")
        XCTAssertGreaterThan(flow.phone.frame.height, 0)
        guard flow.reveal(flow.phone) else { return }
        flow.phone.tap()
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(clear.frame.width, 44)
        XCTAssertGreaterThanOrEqual(clear.frame.height, 44)
        clear.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
        XCTAssertFalse(flow.send.isEnabled)
        XCTAssertTrue(flow.keyboard.exists)
        XCTAssertFalse(flow.code.exists)
    }

    func testCodeBackRetainsNumberAndResumesCooldown() {
        let app = launch()
        wechatToGuide(app)
        toBindPhone(app)
        let flow = BindPhoneTestUI(app: app)
        guard send(app, phone: "13800138000") else { return }
        flow.code.typeText("123")
        XCTAssertEqual(flow.code.value as? String, "123")
        flow.back.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        XCTAssertTrue(flow.phone.waitForExistence(timeout: 5))
        XCTAssertEqual(flow.phone.value as? String, "13800138000")
        XCTAssertFalse(flow.code.exists)
        XCTAssertFalse(flow.send.exists)
        XCTAssertTrue(flow.countdown.exists)
        let resume = app.buttons["bindPhone.continueCode"]
        guard flow.reveal(resume) else { return }
        resume.tap()
        guard flow.checkCodeStep(for: "13800138000") else { return }
        XCTAssertTrue(isEmpty(flow.code), "返回修改号码时不能留有旧验证码")
        app.buttons["bindPhone.editPhone"].tap()
        XCTAssertTrue(flow.phone.waitForExistence(timeout: 5))
        XCTAssertEqual(flow.phone.value as? String, "13800138000")
        flow.back.tap()
        XCTAssertTrue(element(app, "bindPhone.page").waitForNonExistence(timeout: 5))
        XCTAssertTrue(element(app, "orders.findEntry").waitForExistence(timeout: 10), "订单只要求已登录")
    }

    func testExpiredCodeCannotBeResubmitted() {
        let app = launch()
        wechatToGuide(app)
        toBindPhone(app)
        fill(app, phone: "13800138000", code: "200030")
        let flow = BindPhoneTestUI(app: app)
        XCTAssertTrue(element(app, "bindPhone.codeError").waitForExistence(timeout: 10))
        XCTAssertTrue(isEmpty(flow.code))
        XCTAssertFalse(flow.code.isEnabled)
        XCTAssertFalse(app.buttons["bindPhone.submit"].exists)
        flow.back.tap()
        XCTAssertTrue(flow.phone.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["bindPhone.continueCode"].exists, "过期后不允许继续输入已核销的码")
        XCTAssertFalse(flow.send.isEnabled)
    }

    func testMergeCancelClearsUsedCodeAndKeepsNumber() {
        checkMerge(confirm: false, shots: false)
    }

    func testMergeConfirmReturnsHomeWithoutSourceOrders() {
        checkMerge(confirm: true, shots: false)
    }
}

// MARK: - 设计稿比对截图（只在给了截图目录时运行）

extension OAuthBindPhoneSmokeTests {
    private func requireShots() throws {
        guard let dir = ProcessInfo.processInfo.environment["COULI_SHOT_DIR"], !dir.isEmpty else {
            throw XCTSkip("只在设置 TEST_RUNNER_COULI_SHOT_DIR 时截图")
        }
    }

    func testShotsMainFlow() throws {
        try requireShots()
        // 两次独立会话获取新验证码和并号凭据，不用已取消、已核销的验证码重提。
        checkMerge(confirm: false, shots: true)
        checkMerge(confirm: true, shots: true)
    }

    private func checkMerge(confirm: Bool, shots: Bool) {
        let app = launch()
        defer { app.terminate() }
        let flow = BindPhoneTestUI(app: app)
        wechatToGuide(app, shots: shots && !confirm)
        if shots, !confirm {
            save(app, "LoginBindPhoneGuide")
        }
        toBindPhone(app)
        if shots, !confirm {
            save(app, "BindPhone-empty")
        }
        guard flow.reveal(flow.phone), flow.enterPhone("13800005678") else { return }
        if shots, !confirm {
            save(app, "BindPhone-keyboard")
        }
        flow.send.tap()
        guard flow.checkCodeStep(for: "13800005678") else { return }
        enterCode(app, "123456")
        let merge = app.buttons["并入"]
        XCTAssertTrue(merge.waitForExistence(timeout: 10), "没有弹并号确认")
        XCTAssertTrue(app.buttons["取消"].isHittable)
        XCTAssertFalse(app.staticTexts["13800005678"].exists)
        if confirm {
            merge.tap()
            XCTAssertTrue(element(app, "bindPhone.page").waitForNonExistence(timeout: 10))
            XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 10))
            XCTAssertTrue(ShellTabBar.button(app, "首页").isSelected)
            XCTAssertFalse(ShellTabBar.button(app, "订单").isSelected)
            XCTAssertFalse(element(app, "orders.findEntry").exists, "切换身份后不能自动恢复原账号的订单待办")
            if shots {
                save(app, "BindPhoneMerge-confirmed-home")
            }
        } else {
            cancelMerge(flow, shots: shots)
        }
    }

    private func cancelMerge(_ flow: BindPhoneTestUI, shots: Bool) {
        let app = flow.app
        let merge = app.buttons["并入"]
        if shots {
            save(app, "BindPhoneMerge")
        }
        app.buttons["取消"].tap()
        XCTAssertTrue(merge.waitForNonExistence(timeout: 5))
        XCTAssertTrue(flow.code.waitForExistence(timeout: 5))
        XCTAssertTrue(isEmpty(flow.code), "取消并号必须清空已核销的验证码")
        XCTAssertFalse(app.buttons["bindPhone.submit"].exists)
        XCTAssertTrue(flow.delivery.label.contains("138****5678"))
        XCTAssertFalse(element(app, "orders.findEntry").exists)
        if shots {
            save(app, "BindPhoneMerge-cancelled")
        }
        flow.back.tap()
        XCTAssertTrue(flow.phone.waitForExistence(timeout: 5))
        XCTAssertEqual(flow.phone.value as? String, "13800005678")
        if shots {
            save(app, "BindPhone")
        }
    }

    func testShotsBindingRisk() throws {
        try requireShots()
        let app = launch()
        wechatToGuide(app)
        toBindPhone(app)
        fill(app, phone: "13800004444")
        XCTAssertTrue(app.buttons["联系客服申诉"].waitForExistence(timeout: 10), "44001 没有申诉入口")
        save(app, "BindPhone-risk-44001")
        app.buttons["知道了"].tap()
        XCTAssertTrue(app.buttons["联系客服申诉"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(element(app, "bindPhone.page").exists)
    }

    func testShotsWrongCodeAndRecovery() throws {
        try requireShots()
        let app = launch()
        wechatToGuide(app)
        toBindPhone(app)
        fill(app, phone: "13800138000", code: "111111")
        XCTAssertTrue(element(app, "bindPhone.codeError").waitForExistence(timeout: 10))
        XCTAssertTrue(isEmpty(app.textFields["bindPhone.code"]))
        save(app, "BindPhone-wrong-code-20002")
        enterCode(app, "123456")
        XCTAssertTrue(element(app, "orders.findEntry").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "bindPhone.page").waitForNonExistence(timeout: 10))
        save(app, "BindPhone-done-resumed-pending")
    }

    /// G07：结果未知 → 待确认卡（假服务 13800009999 第一次响应丢失）→【确认上一次提交】→ 已绑定。
    func testShotsPendingConfirm() throws {
        try requireShots()
        let app = launch()
        wechatToGuide(app)
        toBindPhone(app)
        fill(app, phone: "13800009999")
        XCTAssertTrue(element(app, "bindPhone.pending").waitForExistence(timeout: 15), "结果未知没有进待确认")
        save(app, "BindPhone-pending-confirm")
        app.buttons["bindPhone.pending.confirm"].tap()
        XCTAssertTrue(element(app, "orders.findEntry").waitForExistence(timeout: 10))
        save(app, "BindPhone-pending-confirmed")
    }

    /// 引导【暂不】：只恢复（订单只需登录 → 打开）。
    func testShotsGuideSkip() throws {
        try requireShots()
        let app = launch()
        wechatToGuide(app)
        app.buttons["暂不"].tap()
        XCTAssertTrue(element(app, "orders.findEntry").waitForExistence(timeout: 10))
        save(app, "LoginBindPhoneGuide-skip-resumed-pending")
    }

    /// 关掉假微信适配器（同 Release：正式适配器恒不可用）：只剩「通过 Apple 登录」（Release 里 Apple 也按 entitlement 开关隐藏，I01）。
    func testShotsWechatHidden() throws {
        try requireShots()
        let app = launch(["-CouliFakeOAuth", "wechat=hidden"])
        openLogin(app)
        _ = reveal(app, "login.apple")
        XCTAssertFalse(element(app, "login.wechat").exists, "适配器不可用时不显示微信")
        save(app, "Login-adapter-unavailable-no-wechat")
    }

    /// 第三方登录 44001：弹窗带申诉入口，不套用短信注册的专用说明。
    func testShotsLoginRisk() throws {
        try requireShots()
        let app = launch(["-CouliFakeOAuth", "login=risk"])
        openLogin(app)
        element(app, "login.agreeCheckbox").tap()
        reveal(app, "login.wechat").tap()
        XCTAssertTrue(app.buttons["联系客服申诉"].waitForExistence(timeout: 10))
        save(app, "Login-wechat-risk-44001")
    }

    /// 200% 字号与 320 宽：登录页第三方区、引导、绑手机页（含键盘）、并号弹窗。
    func testShotsAdaptations() throws {
        try requireShots()
        let variants: [([String], String)] = [
            (["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"], "AdaptLargeText200"),
            (["-CouliDebugLayoutWidth", "320"], "AdaptNarrow320"),
        ]
        for (extra, prefix) in variants {
            let app = launch(extra)
            openLogin(app)
            _ = reveal(app, "login.wechat")
            save(app, "\(prefix)Login-wechat")
            element(app, "login.wechat").tap()
            XCTAssertTrue(app.buttons["同意并登录"].waitForExistence(timeout: 5))
            app.buttons["同意并登录"].tap()
            XCTAssertTrue(app.buttons["去绑定"].waitForExistence(timeout: 10))
            save(app, "\(prefix)LoginBindPhoneGuide")
            toBindPhone(app)
            save(app, "\(prefix)BindPhone")
            guard send(app, phone: "13800005678") else { return }
            save(app, "\(prefix)BindPhone-keyboard")
            enterCode(app, "123456")
            XCTAssertTrue(app.buttons["并入"].waitForExistence(timeout: 10))
            save(app, "\(prefix)BindPhoneMerge")
            app.terminate()
        }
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

import XCTest

/// FU-LOGIN-KEYBOARD-AVOID-ios 评审 r2（review-r2 S2-1 / S2-2）补的两条用例；主文件 FuLoginKeyboardAvoidTests.swift 已到
/// swiftlint 行数上限，拆到这里。导航、停稳、断言辅助都复用主文件。不截图；失败信息带全几何（`geometry`）。
extension FuLoginKeyboardAvoidTests {
    private static let maxType = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]

    /// 375 宽与最大字号按普通档检查，不能误套用 320 的极端档容差。
    func testBindPhone375AXXXLUsesNormalFloors() {
        let page = "绑手机手机号步"
        let tier = "w375-AXXXL"
        let app = launch(["-CouliDebugLayoutWidth", "375"] + Self.maxType)
        defer {
            app.terminate()
            geometry = nil
        }
        XCTAssertFalse(Self.narrowBind(page, tier), "375 宽不得按极端档放宽")
        guard openBindPhone(app, page, tier) else { return }
        let flow = BindPhoneTestUI(app: app)
        guard checkBindPhoneKeyboard(flow, tier: tier) else { return }
        flow.done.tap()
        XCTAssertTrue(flow.keyboard.waitForNonExistence(timeout: 5))
        XCTAssertEqual(flow.phone.value as? String, "13800005678")
        XCTAssertFalse(app.buttons["bindPhone.phoneClear"].exists)
    }

    /// 大字档先在展开键盘前露出元素，默认档保留最初布局作为位移基准。
    func checkBindPhoneKeyboard(_ flow: BindPhoneTestUI, tier: String) -> Bool {
        let page = "绑手机手机号步"
        let ctx = "\(page)/\(tier)"
        let app = flow.app
        let field = flow.phone
        let button = flow.send
        guard flow.reveal(field, allowScroll: tier != "normal"),
              need(field, 5, "\(ctx)：缺手机号框 bindPhone.phone"),
              settle("\(ctx)：聚焦前手机号框位置停稳", [field, flow.back]) else { return false }
        flow.assertPhoneStep()
        let before = field.frame
        geometry = { [unowned self] in
            geometryLine(app, field: field, primary: button, bar: [button], top: bindPhoneTopBarBottom(app))
        }
        guard flow.enterPhone("13800005678"), check(app, page, tier, button),
              settle("\(ctx)：输入框、完成栏和按钮停稳", [field, flow.done, button, flow.keyboard]) else { return false }
        if let geometry {
            print("KBDGEOM|bind|\(tier)|\(geometry())")
        }
        let upper = bindPhoneTopBarBottom(app)
        XCTAssertGreaterThanOrEqual(field.frame.minY, upper, "\(ctx)：手机号上沿被顶栏遮挡")
        XCTAssertGreaterThanOrEqual(flow.done.frame.width, 44)
        XCTAssertTrue(flow.done.isHittable)
        XCTAssertFalse(flow.done.frame.intersects(button.frame), "\(ctx)：【完成】遮挡发码按钮")
        XCTAssertEqual(app.buttons.matching(identifier: "bindPhone.getCode").count, 1)
        XCTAssertFalse(app.buttons["bindPhone.submit"].exists)
        checkFieldVisible(app, page, tier, field, within: (upper, barTop([button])))
        checkAboveBar(ctx, field, barTop: barTop([button]), floor: Self.margin(page, tier))
        if tier == "normal" {
            checkFieldUnmoved(page, tier, field, before)
        }
        return true
    }

    func checkBindCodeKeyboard(_ flow: BindPhoneTestUI, tier: String) {
        let page = "绑手机验证码步"
        let app = flow.app
        let code = flow.code
        let done = flow.done
        geometry = { [unowned self] in
            geometryLine(app, field: code, primary: done, bar: [], top: bindPhoneTopBarBottom(app))
        }
        guard flow.checkCodeStep(for: "13800005678"),
              settle("\(page)/\(tier)：验证码和键盘停稳", [code, done, flow.keyboard]) else { return }
        checkFieldVisible(app, page, tier, code, within: (bindPhoneTopBarBottom(app), done.frame.minY))
        XCTAssertTrue(code.isHittable)
        XCTAssertFalse(done.frame.intersects(code.frame))
        code.typeText("12345")
        XCTAssertEqual(code.value as? String, "12345")
        XCTAssertFalse(app.buttons["bindPhone.submit"].exists)
        XCTAssertFalse(app.buttons["并入"].exists)
        done.tap()
        XCTAssertTrue(flow.keyboard.waitForNonExistence(timeout: 5))
        XCTAssertEqual(code.value as? String, "12345", "完成只收起键盘，不清空、不提交")
        let help = app.buttons["bindPhone.help"]
        guard flow.reveal(help) else { return }
        XCTAssertGreaterThanOrEqual(help.frame.height, 44)
        XCTAssertTrue(help.isHittable)
    }

    /// 登录只展示已经确认的待绑定码。大字和窄屏下不应再出现会遮挡表单的手填框。
    func testLoginHasOnePhoneFieldAndAccessibleHelpAtLargestText() {
        let tiers = [("AXXXL", Self.maxType), ("w320-AXXXL", ["-CouliDebugLayoutWidth", "320"] + Self.maxType)]
        for (tier, extra) in tiers {
            let app = launch(extra)
            defer { app.terminate() }
            guard openLogin(app, "登录手机号步", tier) else { continue }
            XCTAssertFalse(element(app, "login.inviteEntry").exists)
            XCTAssertFalse(app.textFields["login.invite"].exists)
            XCTAssertEqual(app.textFields.matching(identifier: "login.phone").count, 1)
            guard reveal(app, "login.help", tier) else { continue }
            XCTAssertTrue(element(app, "login.help").isHittable)
            XCTAssertTrue(element(app, "login.close").isHittable)
        }
    }
}

extension FuLoginKeyboardAvoidTests {
    /// 页面里最高的 scrollView（主 ScrollView；底栏是 safeAreaInset，不在其内）。
    func mainScroll(_ app: XCUIApplication, _ page: String) -> XCUIElement? {
        element(app, page).scrollViews.allElementsBoundByIndex.max { $0.frame.height < $1.frame.height }
    }

    /// 一行几何：输入框、主按钮、顶栏下沿、栏上沿、键盘（元素不在时写 none，不触发读取失败）。
    func geometryLine(
        _ app: XCUIApplication, field: XCUIElement, primary: XCUIElement, bar: [XCUIElement], top: CGFloat
    ) -> String {
        let keyboard = app.keyboards.firstMatch
        let frames = [field, primary, keyboard].map { $0.exists ? text($0.frame) : "none" }
        return "field=\(frames[0])|primary=\(frames[1])|topBar=\(top)|barTop=\(barTop(bar))|kbd=\(frames[2])"
    }
}

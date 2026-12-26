import XCTest

/// FU-LOGIN-KEYBOARD-AVOID-ios 评审 r2（review-r2 S2-1 / S2-2）补的两条用例；主文件 FuLoginKeyboardAvoidTests.swift 已到
/// swiftlint 行数上限，拆到这里。导航、停稳、断言辅助都复用主文件。不截图；失败信息带全几何（`geometry`）。
extension FuLoginKeyboardAvoidTests {
    private static let maxType = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]

    /// review-r2 S2-1：375 宽 + 最大字号的绑手机手机号步按普通档断言（getCode 离栏上沿、离键盘顶 ≥ 12，输入框整块可见，不享受
    /// 极端档放宽），钉住「375 不得误判成极端档」（只有 320 + AXXXL 才是 D10-2495 / 2496 的极端档）。
    func testBindPhone375AXXXLUsesNormalFloors() {
        let page = "绑手机手机号步"
        let tier = "w375-AXXXL"
        let ctx = "\(page)/\(tier)"
        let app = launch(["-CouliDebugLayoutWidth", "375"] + Self.maxType)
        defer {
            app.terminate()
            geometry = nil
        }
        guard openBindPhone(app, page, tier) else { return }
        let field = app.textFields["bindPhone.phone"]
        guard need(field, 5, "\(ctx)：缺手机号框 bindPhone.phone") else { return }
        let button = app.buttons["bindPhone.getCode"]
        let submit = app.buttons["bindPhone.submit"]
        geometry = { [unowned self] in
            geometryLine(app, field: field, primary: button, bar: [submit], top: bindPhoneTopBarBottom(app))
        }
        type(field, "13800005678")
        guard check(app, page, tier, button), need(submit, 5, "\(ctx)：缺钉底提交栏 bindPhone.submit") else { return }
        if let geometry {
            print("KBDGEOM|bind|\(tier)|\(geometry())")
        }
        XCTAssertFalse(Self.narrowBind(page, tier), "\(ctx)：本档不得按极端档放宽")
        checkAboveBar(ctx, button, barTop: barTop([submit]), floor: Self.margin(page, tier))
        checkFieldVisible(app, page, tier, field, within: (bindPhoneTopBarBottom(app), barTop([submit])))
    }

    /// APP-17：大字和窄屏没有手动邀请码框，手机号页保留协议、帮助，获取验证码可滚动访问。
    func testLoginNoManualInviteFieldAtAccessibilitySizes() {
        let tiers = [("AXXXL", Self.maxType), ("w320-AXXXL", ["-CouliDebugLayoutWidth", "320"] + Self.maxType)]
        for (tier, extra) in tiers {
            let app = launch(extra)
            defer { app.terminate() }
            let page = "登录手机号步·邀请码"
            let ctx = "\(page)/\(tier)"
            guard openLogin(app, page, tier) else { continue }
            XCTAssertFalse(element(app, "login.inviteEntry").exists)
            XCTAssertFalse(element(app, "login.invite").exists)
            XCTAssertFalse(element(app, "login.settings").exists)
            for id in ["login.agreeCheckbox", "login.link.privacy", "login.getCode", "login.help"] {
                XCTAssertTrue(reveal(app, id, ctx))
            }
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

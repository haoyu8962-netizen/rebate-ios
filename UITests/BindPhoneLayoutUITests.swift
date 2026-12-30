import XCTest

/// 真实 Debug 页面。绑手机分两步，只有发码或冷却期间继续输入才会显示六格验证码。
/// 输入框高度在切换步骤前后分别采样，按钮可点区域与描边检查覆盖获取和继续两个状态。
@MainActor
final class BindPhoneLayoutUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testNarrowLargeTextPhoneOneLineAndCodeButtonLooksLikeButton() throws {
        let app = launchToBindPhone(["-CouliDebugLayoutWidth", "320",
                                     "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        try checkPage(app, tier: "320 宽 + 200%")
    }

    func testAccessibilityXXXLPhoneOneLineAndCodeButtonLooksLikeButton() throws {
        let app = launchToBindPhone(["-UIPreferredContentSizeCategoryName",
                                     "UICTContentSizeCategoryAccessibilityXXXL"])
        try checkPage(app, tier: "AXXXL")
    }

    // MARK: - 判据

    private func checkPage(_ app: XCUIApplication, tier: String) throws {
        let flow = BindPhoneTestUI(app: app)
        let phone = flow.phone
        guard flow.reveal(phone) else { return }
        flow.assertPhoneStep()
        XCTAssertFalse(flow.send.isEnabled, "[\(tier)] 空手机号不得发码")
        guard flow.enterPhone("13800005678") else { return }
        let phoneHeight = phone.frame.height
        XCTAssertGreaterThan(phoneHeight, 0)
        checkCodeButton(app, flow.send, tier: tier, state: "获取验证码")
        // 主按钮靠近左边缘处能实际发送，不能只在标题文字上可点。
        flow.send.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.5)).tap()
        guard flow.checkCodeStep(for: "13800005678") else { return }
        XCTAssertGreaterThanOrEqual(flow.code.frame.height, 56)
        XCTAssertLessThan(phoneHeight, flow.code.frame.height * 1.5,
                          "[\(tier)] 手机号应保持单行，手机框高 \(phoneHeight)，六格框 \(flow.code.frame)")
        flow.checkCountdownTicks()
        assertSixCells(app, field: flow.code, tier: tier)
        flow.done.tap()
        XCTAssertTrue(flow.keyboard.waitForNonExistence(timeout: 5))
        flow.back.tap()
        guard flow.reveal(phone) else { return }
        XCTAssertEqual(phone.value as? String, "13800005678", "[\(tier)] 返回修改号码时号码应保留")
        let resume = app.buttons["bindPhone.continueCode"]
        guard flow.reveal(resume) else { return }
        XCTAssertFalse(flow.send.exists)
        XCTAssertTrue(flow.countdown.exists)
        checkCodeButton(app, resume, tier: tier, state: "继续输入验证码")
        resume.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
        XCTAssertTrue(flow.checkCodeStep(for: "13800005678"))
    }

    /// 六格对读屏合并为一个原生输入框。用空格子的两侧描边判定实际是一排六格，而非普通长输入框。
    private func assertSixCells(_ app: XCUIApplication, field: XCUIElement, tier: String) {
        let frame = field.frame
        guard let pixels = ScreenPixels(app.screenshot().image) else {
            return XCTFail("[\(tier)] 验证码截图读不出像素")
        }
        let gap = min(12, max(4, (frame.width - 52 * 6) / 5))
        let width = (frame.width - 5 * gap) / 6
        XCTAssertGreaterThan(width, 0)
        for index in 0..<6 {
            let left = frame.minX + CGFloat(index) * (width + gap)
            let reference = pixels.rgb(left + width / 2, frame.midY)
            for edge in [left, left + width] {
                let marked = stride(from: edge - 1.5, through: edge + 1.5, by: 0.25).contains { column in
                    ScreenPixels.distance(pixels.rgb(column, frame.midY), reference) > 24
                }
                XCTAssertTrue(marked, "[\(tier)] 验证码第 \(index + 1) 格在 \(edge) 缺少边线，整排 \(frame)")
            }
        }
    }

    /// 命中区 ≥ 44×44。通栏按钮左缘或右缘 0.5～4.5pt 内有一列在竖直中段
    /// （上下各去 25%）≥ 90% 的点与按钮外侧 3pt 处（卡片底）颜色差 > 24：描边或底色都算，光秃秃的文字（两侧是 12pt 留白）不算。
    private func checkCodeButton(_ app: XCUIApplication, _ button: XCUIElement, tier: String, state: String) {
        let flow = BindPhoneTestUI(app: app)
        guard flow.requireVisible(button, "\(tier) \(state)") else { return }
        XCTAssertTrue(button.isEnabled)
        XCTAssertTrue(button.isHittable)
        let frame = button.frame
        XCTAssertGreaterThanOrEqual(frame.height, 44, "[\(tier) \(state)] ④ 点击区高 ≥ 44：\(frame)")
        XCTAssertGreaterThanOrEqual(frame.width, 44, "[\(tier) \(state)] ④ 点击区宽 ≥ 44：\(frame)")
        XCTAssertGreaterThanOrEqual(frame.width, flow.phone.frame.width, "[\(tier)] 主按钮应占满表单的可用宽度")
        XCTAssertGreaterThanOrEqual(frame.minY, flow.phone.frame.maxY, "[\(tier)] 通栏按钮在手机号框下方")
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "BindPhoneLayout-\(tier)-\(state)"
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let pixels = ScreenPixels(shot.image) else {
            XCTFail("[\(tier) \(state)] 截图读不出像素")
            return
        }
        let outsideX = frame.minX - 3 > 1 ? frame.minX - 3 : frame.maxX + 3
        let reference = pixels.rgb(outsideX, frame.midY)
        let rows = Array(stride(from: frame.minY + frame.height * 0.25, through: frame.maxY - frame.height * 0.25,
                                by: 1))
        var edged = false
        for inset in stride(from: 0.5, through: 4.5, by: 1.0) {
            for column in [frame.minX + inset, frame.maxX - inset] {
                let differing = rows.filter { ScreenPixels.distance(pixels.rgb(column, $0), reference) > 24 }.count
                if !rows.isEmpty, Double(differing) >= 0.9 * Double(rows.count) {
                    edged = true
                }
            }
        }
        XCTAssertTrue(edged, "[\(tier) \(state)] ④ 换到输入框下方后要有按钮外观（描边或底色），不能是一行光秃秃的字：框 \(frame)，"
            + "外侧底色 \(reference)")
    }

    // MARK: - 走到绑手机页（同 OAuthBindPhoneSmokeTests 的链路）

    private func launchToBindPhone(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
                                "-CouliHideDebugInfo", "1"]
        app.launchArguments += extra
        app.launch()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30), "没有进入 Tab 外壳")
        ShellTabBar.tap(app, "订单")
        XCTAssertTrue(element(app, "login.page").waitForExistence(timeout: 10), "游客点订单没有进登录页")
        reveal(app, "login.wechat").tap()
        XCTAssertTrue(app.buttons["同意并登录"].waitForExistence(timeout: 5), "未勾选时没有弹确认框")
        app.buttons["同意并登录"].tap()
        let bind = app.buttons["去绑定"]
        XCTAssertTrue(bind.waitForExistence(timeout: 10), "第三方新号没有弹绑手机引导")
        if !bind.isHittable {
            app.swipeUp()
        }
        bind.tap()
        XCTAssertTrue(element(app, "bindPhone.page").waitForExistence(timeout: 10), "没有进绑手机页")
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func reveal(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        let target = element(app, id)
        var found = target.waitForExistence(timeout: 5)
        let screen = app.windows.firstMatch.frame
        for _ in 0..<6 where !found || !target.isHittable || !screen.contains(target.frame) {
            app.swipeUp()
            found = target.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(found, "没有 \(id)")
        return target
    }
}

/// 整屏截图的 RGBA 像素（按屏幕点坐标取色）。
private struct ScreenPixels {
    let width: Int
    let height: Int
    let scale: CGFloat
    private let bytes: [UInt8]

    init?(_ image: UIImage) {
        guard let cg = image.cgImage else { return nil }
        width = cg.width
        height = cg.height
        scale = CGFloat(cg.width) / max(image.size.width, 1)
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: cg.width,
                height: cg.height,
                bitsPerComponent: 8,
                bytesPerRow: cg.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return true
        }
        guard drawn else { return nil }
        bytes = buffer
    }

    func rgb(_ px: CGFloat, _ py: CGFloat) -> [Int] {
        let column = min(max(Int(px * scale), 0), width - 1)
        let row = min(max(Int(py * scale), 0), height - 1)
        let index = (row * width + column) * 4
        return [Int(bytes[index]), Int(bytes[index + 1]), Int(bytes[index + 2])]
    }

    static func distance(_ lhs: [Int], _ rhs: [Int]) -> Int {
        zip(lhs, rhs).map { abs($0 - $1) }.max() ?? 0
    }
}

/// 同一条真实发码路径供布局、键盘、冒烟、截图测试复用。只有准备聚焦或已收起键盘后允许滚动。
@MainActor
struct BindPhoneTestUI {
    let app: XCUIApplication

    var phone: XCUIElement {
        app.textFields["bindPhone.phone"]
    }

    var code: XCUIElement {
        app.textFields["bindPhone.code"]
    }

    var send: XCUIElement {
        app.buttons["bindPhone.getCode"]
    }

    var back: XCUIElement {
        app.buttons["bindPhone.back"]
    }

    var done: XCUIElement {
        app.buttons["bindPhone.keyboardDone"]
    }

    var keyboard: XCUIElement {
        app.keyboards.firstMatch
    }

    var countdown: XCUIElement {
        app.staticTexts["bindPhone.countdown"]
    }

    var delivery: XCUIElement {
        app.staticTexts["bindPhone.delivery"]
    }

    private var title: XCUIElement {
        app.descendants(matching: .any)["bindPhone.title"].firstMatch
    }

    private var top: CGFloat {
        max(back.frame.maxY, title.frame.maxY)
    }

    private func fullyVisible(_ target: XCUIElement) -> Bool {
        guard target.exists, target.isHittable else { return false }
        let frame = target.frame
        let window = app.windows.firstMatch.frame
        let lower = min(keyboard.exists ? keyboard.frame.minY : window.maxY,
                        done.exists ? done.frame.minY : window.maxY)
        return !frame.isEmpty && window.contains(frame) && frame.minY >= top && frame.maxY <= lower
    }

    @discardableResult
    func requireVisible(_ target: XCUIElement, _ context: String) -> Bool {
        UIWait.until("\(context)：控件未完整露出或不可点", ceiling: 5) { fullyVisible(target) }
    }

    /// AX5 时输入框可能存在但在窗口外。按目标位置小步拖动，不把「存在」当作已经能聚焦。
    @discardableResult
    func reveal(_ target: XCUIElement, allowScroll: Bool = true) -> Bool {
        guard back.waitForExistence(timeout: 5), title.waitForExistence(timeout: 5)
        else {
            XCTFail("绑定页缺少返回或标题")
            return false
        }
        if allowScroll, !keyboard.exists {
            _ = target.waitForExistence(timeout: 2)
            for _ in 0..<8 {
                if fullyVisible(target) {
                    return true
                }
                scrollToward(target)
            }
        }
        return requireVisible(target, "绑定页")
    }

    private func scrollToward(_ target: XCUIElement) {
        let window = app.windows.firstMatch.frame
        let frame = target.exists ? target.frame : .zero
        let upper = top + 12
        let lower = window.maxY - 48
        let distance = !frame.isEmpty && frame.minY < upper
            ? max(64, upper - frame.minY) : -max(80, frame.isEmpty ? 200 : frame.maxY - lower)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let startY = distance < 0 ? lower : upper
        let endY = min(lower, max(upper, startY + distance))
        let start = origin.withOffset(CGVector(dx: window.midX, dy: startY))
        let end = origin.withOffset(CGVector(dx: window.midX, dy: endY))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
    }

    func assertPhoneStep() {
        XCTAssertEqual(app.textFields.matching(identifier: "bindPhone.phone").count, 1)
        XCTAssertFalse(app.textViews["bindPhone.phone"].exists)
        XCTAssertFalse(app.staticTexts["+86"].exists)
        XCTAssertFalse(app.buttons["+86"].exists)
        XCTAssertFalse(app.buttons["暂不绑定"].exists)
        XCTAssertFalse(app.buttons["bindPhone.submit"].exists)
        XCTAssertFalse(code.exists)
        XCTAssertGreaterThanOrEqual(back.frame.width, 44)
        XCTAssertGreaterThanOrEqual(back.frame.height, 44)
    }

    /// 先确认键盘已出现，再输入。不得用再次点击或输入后的滚动掩盖失焦及避让缺陷。
    @discardableResult
    func enterPhone(_ number: String, typing raw: String? = nil) -> Bool {
        phone.tap()
        guard keyboard.waitForExistence(timeout: 5), done.waitForExistence(timeout: 5) else {
            XCTFail("点击手机号后没有聚焦或缺少【完成】")
            return false
        }
        phone.typeText(raw ?? number)
        return UIWait.until("本机号码应为 11 位，发码入口可用", ceiling: 5) {
            phone.value as? String == number && send.exists && send.isEnabled && send.isHittable
        }
    }

    /// 只有服务端受理发码后才切换；六格共用一个系统输入框，倒计时没有按钮行为。
    @discardableResult
    func checkCodeStep(for number: String) -> Bool {
        guard code.waitForExistence(timeout: 10), countdown.waitForExistence(timeout: 5),
              keyboard.waitForExistence(timeout: 5), done.waitForExistence(timeout: 5) else {
            XCTFail("发码后缺验证码框、倒计时或带【完成】的键盘")
            return false
        }
        XCTAssertEqual(app.textFields.matching(identifier: "bindPhone.code").count, 1)
        XCTAssertTrue(delivery.label.contains("\(number.prefix(3))****\(number.suffix(4))"))
        XCTAssertFalse(delivery.label.contains(number))
        XCTAssertFalse(phone.exists)
        XCTAssertFalse(send.exists)
        XCTAssertFalse(app.buttons["bindPhone.resend"].exists)
        XCTAssertFalse(app.buttons["bindPhone.submit"].exists)
        XCTAssertTrue(app.buttons["bindPhone.help"].exists)
        XCTAssertTrue(app.buttons["bindPhone.editPhone"].exists)
        XCTAssertTrue(done.isHittable)
        XCTAssertGreaterThanOrEqual(done.frame.width, 44)
        return requireVisible(code, "发码后六格与键盘")
    }

    func checkCountdownTicks() {
        guard let start = remaining(), (1...60).contains(start) else { return XCTFail("倒计时秒数无效") }
        UIWait.until("倒计时应实际减少", ceiling: 5) {
            guard let value = remaining() else { return false }
            return value > 0 && value < start
        }
    }

    private func remaining() -> Int? {
        guard countdown.exists, countdown.label.contains("秒后可重新获取") else { return nil }
        return Int(countdown.label.prefix(while: \.isNumber))
    }
}

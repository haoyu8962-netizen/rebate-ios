import XCTest

/// DS-02-iOS-2。使用调试目录的真实系统控件，验证可用性和状态，不触发业务接口。
@MainActor
final class ControlsCatalogTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        app.terminate()
    }

    private func launch(_ section: Int) {
        app.launchArguments = [
            "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
            "-CouliHideDebugInfo", "1", "-CouliCatalogPage", "Controls", "-CouliCatalogSection", String(section),
        ]
        app.launch()
        XCTAssertTrue(item("coupon").waitForExistence(timeout: 20), app.debugDescription)
    }

    private func item(_ key: String) -> XCUIElement {
        app.descendants(matching: .any)["controls." + key].firstMatch
    }

    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "controls-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func checkHit(_ control: XCUIElement) {
        XCTAssertTrue(control.isHittable, control.description)
        XCTAssertGreaterThanOrEqual(control.frame.width, 44, control.description)
        XCTAssertGreaterThanOrEqual(control.frame.height, 44, control.description)
        XCTAssertFalse(control.label.isEmpty, control.description)
    }

    private func verifyToggle(_ control: XCUIElement, enabled: Bool) {
        XCTAssertTrue(control.isHittable, control.description)
        XCTAssertFalse(control.label.isEmpty, control.description)
        let before = control.value as? String
        XCTAssertEqual(before, enabled ? "1" : "0", control.description)
        control.tap()
        XCTAssertEqual(control.value as? String, enabled ? "0" : "1", control.description)
    }

    func testVerificationAtLargeText() {
        launch(2)
        let input = app.textFields["controls.code"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        for _ in 0..<5 where !input.isHittable || input.frame.maxY > app.frame.maxY {
            app.swipeUp()
        }
        XCTAssertTrue(input.isHittable)
        XCTAssertGreaterThanOrEqual(input.frame.height, 44)
        input.tap()
        input.typeText("482913")
        XCTAssertEqual(input.value as? String, "482913")
        keep("code-six")
        input.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(input.value as? String, "48291")
        keep("code-five")
        let done = app.buttons["input.keyboard.done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 6))
        XCTAssertEqual(input.value as? String, "48291")
        keep("code-blurred")
    }

    func testLightToggleAndFieldState() {
        launch(0)
        keep("light")
        let coupon = item("coupon")
        let price = item("range")
        checkHit(coupon)
        checkHit(price)
        // 系统按钮式 Toggle 保留 Switch 语义，开关值取 value；取值按钮的条件选择态取 isSelected。
        XCTAssertEqual(coupon.elementType, .switch)
        verifyToggle(coupon, enabled: false)
        keep("coupon-selected")
        XCTAssertTrue(price.isSelected)
        price.tap()
        XCTAssertEqual(price.label, "价格区间")
        XCTAssertFalse(price.isSelected)
        let check = item("check")
        checkHit(check)
        verifyToggle(check, enabled: false)
        XCTAssertFalse(item("disabled").isEnabled)
        verifyToggle(item("switch"), enabled: true)
        keep("changed")
        verifyToggle(coupon, enabled: true)
        verifyToggle(check, enabled: true)
        verifyToggle(item("switch"), enabled: false)
        let field = item("query")
        XCTAssertTrue(field.isHittable)
        field.tap()
        field.typeText("milk")
        XCTAssertEqual(field.value as? String, "milk")
        XCTAssertEqual(field.label, "商品关键词")
    }

    func testDarkControls() throws {
        launch(1)
        keep("dark")
        checkHit(item("range"))
        checkHit(item("coupon"))
        if #available(iOS 17.0, *) {
            try app.performAccessibilityAudit(for: [
                .elementDetection,
                .hitRegion,
                .sufficientElementDescription,
                .trait,
            ])
        }
    }

    func testLargeTextControlsRemainReachable() {
        launch(2)
        keep("large")
        let coupon = item("coupon")
        let price = item("range")
        checkHit(coupon)
        checkHit(price)
        XCTAssertFalse(coupon.frame.insetBy(dx: 1, dy: 1).intersects(price.frame))
        let note = item("note")
        for _ in 0..<3 where !note.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(note.isHittable, app.debugDescription)
        keep("large-bottom")
        note.tap()
        note.typeText("milk\nmore")
        XCTAssertEqual(note.value as? String, "milk\nmore")
    }
}

import XCTest

/// DSX-62。使用 App 的实际窗口和本机测试服务，不依赖线上页面或真实账号。
@MainActor
final class AccessibilityAuditTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        guard #available(iOS 17.0, *) else { throw XCTSkip("系统无障碍审计自 iOS 17 开始支持") }
        app.launchArguments = ["-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer",
                               "-CouliHideDebugInfo", "1", "-CouliUpdateReset", "1", "-CouliHomeTestReset", "1"]
        if ProcessInfo.processInfo.environment["COULI_AUDIT_SYSTEM_THEME"] == "1" {
            app.launchArguments += ["-CouliFollowSystemAppearance", "YES"]
        }
        app.launchEnvironment["COULI_TEST_AGENT_ENTRY"] = "enabled"
        app.launchEnvironment["COULI_TEST_AGENT_CONVERSATION"] = "existing"
        app.launch()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 25))
    }

    override func tearDown() async throws {
        app.terminate()
    }

    func testHomeAudit() throws {
        try audit("home.search")
    }

    func testAgentAudit() throws {
        ShellTabBar.tap(app, "AI 助手")
        try audit("agent.welcome")
    }

    func testLoginAudit() throws {
        ShellTabBar.tap(app, "订单")
        try audit("login.phone")
    }

    func testSearchResultsAudit() throws {
        element("home.search").tap()
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("milk")
        app.buttons["search.submit"].tap()
        try audit("search.card.0")
    }

    // 视口边缘的内容可能落在系统标签栏的半透明遮罩下。滚动到完整可见后，再检查名称和可达性。
    func testCategoryLabelsClearTabBarAfterScroll() {
        let list = element("home.list")
        XCTAssertTrue(list.waitForExistence(timeout: 12))
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.8))
        let end = list.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.35))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        keep(app, "categories-visible")
        let tabBar = ShellTabBar.bar(app)
        let categories = element("home.section.default_icons")
        XCTAssertTrue(categories.waitForExistence(timeout: 4), app.debugDescription)
        for (index, name) in ["超市百货", "食品生鲜", "母婴用品", "美妆个护", "家居日用", "数码家电"].enumerated() {
            let item = categories.buttons[name]
            XCTAssertTrue(item.waitForExistence(timeout: 4), name)
            XCTAssertLessThan(item.frame.maxY, tabBar.frame.minY, name)
            XCTAssertTrue(item.isHittable, name)
            XCTAssertGreaterThanOrEqual(item.frame.width, 44)
            XCTAssertGreaterThanOrEqual(item.frame.height, 44)
            keep(item.staticTexts[name], "category-\(index)")
        }
    }

    func testWalletShortcutIsFullyVisibleAfterScroll() {
        ShellTabBar.tap(app, "AI 助手")
        let orders = element("agent.chip.orders")
        XCTAssertTrue(orders.waitForExistence(timeout: 10))
        orders.swipeLeft()
        let wallet = element("agent.chip.wallet")
        XCTAssertTrue(wallet.waitForExistence(timeout: 6))
        XCTAssertTrue(wallet.isHittable)
        XCTAssertTrue(app.frame.contains(wallet.frame))
        XCTAssertFalse(wallet.label.isEmpty)
        keep(wallet, "wallet-shortcut")
        keep(app, "shortcuts-visible")
    }

    private func keep(_ item: XCUIElement, _ name: String) {
        let shot = XCTAttachment(screenshot: item.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func audit(_ ready: String) throws {
        XCTAssertTrue(element(ready).waitForExistence(timeout: 15))
        guard #available(iOS 17.0, *) else { return }
        continueAfterFailure = true
        // 导航字号按 §10.4 在约 200% 封顶。系统的字号、颜色和截字结果另跑完整审计，保留原始问题与截屏。
        // 默认审计检查所有可见控件的名称、角色、可发现性与可点击范围，不豁免任何节点。
        let options = ProcessInfo.processInfo.environment
        if options["COULI_FULL_ACCESSIBILITY_AUDIT"] == "1" {
            try app.performAccessibilityAudit()
        } else if options["COULI_CONTRAST_AUDIT"] == "1" {
            keep(app, "contrast-" + ready)
            try app.performAccessibilityAudit(for: [.contrast])
        } else {
            try app.performAccessibilityAudit(for: [
                .elementDetection,
                .hitRegion,
                .sufficientElementDescription,
                .trait,
            ])
        }
    }
}

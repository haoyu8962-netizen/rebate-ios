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

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func audit(_ ready: String) throws {
        XCTAssertTrue(element(ready).waitForExistence(timeout: 15))
        guard #available(iOS 17.0, *) else { return }
        continueAfterFailure = true
        // 导航字号按 §10.4 在约 200% 封顶。系统的字号、颜色和截字结果另跑完整审计，保留原始问题与截屏。
        // 默认审计检查所有可见控件的名称、角色、可发现性与可点击范围，不豁免任何节点。
        if ProcessInfo.processInfo.environment["COULI_FULL_ACCESSIBILITY_AUDIT"] == "1" {
            try app.performAccessibilityAudit()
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

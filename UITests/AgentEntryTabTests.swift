import XCTest

/// APP-10-ios。用真实 TabView 与假服务的配置响应核对第二个标签和首页入口。
final class AgentEntryTabTests: HomeVisualUITestCase {
    func testBothSwitchesShowAgentAndOpenConversation() throws {
        try checkEntry("enabled", agent: true)
    }

    func testHiddenAgentUsesSearch() throws {
        try checkEntry("hidden", agent: false)
    }

    func testPausedServiceUsesSearchEvenIfEntryFlagRemainsOn() throws {
        try checkEntry("offline", agent: false)
    }

    func testBothOffUseSearchAndNeverOpenConversation() throws {
        try checkEntry("disabled", agent: false)
    }

    private func checkEntry(_ mode: String, agent: Bool) throws {
        app.launchArguments = ["-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer",
                               "-CouliHomeTestReset", "1", "-CouliHideDebugInfo", "1",
                               "-CouliUpdateReset", "1", "-CouliHomeVisual", "1"]
        // 默认的设计对照窗口为 390 × 844，真实设备截图需要包含完整的状态栏和底部安全区。
        let screen = XCUIScreen.main.screenshot().image.size
        var scene = HomeVisualCase.standard(width: Int(screen.width))
        scene.height = Int(screen.height)
        app.launchEnvironment["COULI_HOME_VISUAL_REQUEST"] = try HomeVisualFiles.request(scene)
        app.launchEnvironment["COULI_TEST_AGENT_ENTRY"] = mode
        app.launchEnvironment["COULI_TEST_AGENT_CONVERSATION"] = "existing"
        app.launch()
        XCTAssertTrue(element("home.visual.ready").waitForExistence(timeout: 20))
        let title = agent ? "AI 助手" : "搜索"
        let alternate = agent ? "搜索" : "AI 助手"
        let bar = ShellTabBar.bar(app)
        XCTAssertTrue(ShellTabBar.button(app, title).waitForExistence(timeout: 12))
        XCTAssertTrue(ShellTabBar.button(app, "首页").isSelected)
        XCTAssertFalse(ShellTabBar.button(app, alternate).exists)
        XCTAssertEqual(bar.buttons.count, ShellTabBar.tabCount)
        XCTAssertEqual(bar.buttons.element(boundBy: 1).label, title)
        XCTAssertEqual(element("home.askAI").exists, agent)
        XCTAssertEqual(try diagnostics().unexpectedRequests, 0)
        let shot = app.screenshot()
        XCTAssertEqual(shot.image.size, screen)
        let screenshot = XCTAttachment(screenshot: shot)
        screenshot.name = "entry-" + mode
        screenshot.lifetime = .keepAlways
        add(screenshot)
        ShellTabBar.tap(app, title)
        if agent {
            XCTAssertTrue(element("agent.welcome").waitForExistence(timeout: 12))
            XCTAssertTrue(ShellTabBar.button(app, title).isSelected)
        } else {
            XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 12))
            XCTAssertFalse(element("agent.welcome").exists)
        }
    }
}

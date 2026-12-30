import XCTest

/// 在模拟器走真实的 API、流解析、反馈与路由，测试服务只返回进程内的虚构数据。
@MainActor
final class AgentConversationTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        app.terminate()
    }

    private func start(_ mode: String, extra: [String] = []) {
        app.launchArguments = ["-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer",
                               "-CouliHideDebugInfo", "1", "-CouliUpdateReset", "1", "-CouliHomeTestReset", "1"] + extra
        app.launchEnvironment["COULI_TEST_AGENT_ENTRY"] = "enabled"
        app.launchEnvironment["COULI_TEST_AGENT_CONVERSATION"] = mode
        app.launch()
        XCTAssertTrue(ShellTabBar.button(app, "AI 助手").waitForExistence(timeout: 20))
        ShellTabBar.tap(app, "AI 助手")
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func show(_ target: XCUIElement) {
        XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !target.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(target.isHittable, app.debugDescription)
    }

    private func keep(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testConsentOpensExpandedAndPullingDownClearsCheckWithoutStartingAChat() {
        start("first")
        let check = element("agent.consent.checked")
        let agree = element("agent.consent.accept")
        let later = app.buttons["暂不使用"]
        XCTAssertTrue(check.waitForExistence(timeout: 15))
        XCTAssertFalse(agree.isEnabled)
        if app.frame.height >= 800 {
            UIWait.until("常规屏打开即可查看暂不使用", ceiling: 5) {
                later.exists && later.isHittable && later.frame.maxY <= self.app.frame.maxY
            }
        }
        keep("ai-expanded-first")
        show(check)
        check.tap()
        XCTAssertTrue(agree.isEnabled)
        let title = app.staticTexts["使用 AI 助手前，请先确认"]
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        for _ in 0..<3 where title.exists {
            let begin = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
            begin.press(forDuration: 0.1, thenDragTo: end)
        }
        let again = app.buttons["重新同意"]
        XCTAssertTrue(again.waitForExistence(timeout: 6))
        XCTAssertFalse(element("agent.input").exists)
        XCTAssertFalse(element("agent.message.user").exists)
        keep("ai-no-decision")
        again.tap()
        XCTAssertTrue(agree.waitForExistence(timeout: 6))
        XCTAssertFalse(agree.isEnabled)
    }

    func testConsentButtonsRemainAccessibleAtLargestTextSize() {
        start("first", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let check = element("agent.consent.checked")
        let accept = element("agent.consent.accept")
        XCTAssertTrue(check.waitForExistence(timeout: 12))
        XCTAssertFalse(accept.isEnabled)
        keep("ai-expanded-large")
        show(check)
        check.tap()
        XCTAssertTrue(accept.isEnabled)
        let decline = app.buttons["暂不使用"]
        show(decline)
        keep("ai-controls-large")
        decline.tap()
        XCTAssertTrue(app.buttons["重新同意"].waitForExistence(timeout: 6))
        XCTAssertFalse(element("agent.input").exists)
    }

    func testRefusalKeepsSearchUsableAndConsentDoesNotAutoSend() {
        start("first")
        let check = element("agent.consent.checked")
        let accept = element("agent.consent.accept")
        show(check)
        XCTAssertFalse(accept.isEnabled)
        let decline = app.buttons["暂不使用"]
        show(decline)
        keep("ai-consent")
        decline.tap()
        let again = app.buttons["重新同意"]
        show(again)
        XCTAssertFalse(element("agent.input").exists)
        keep("ai-declined")
        ShellTabBar.tap(app, "首页")
        element("home.search").tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 8))
        app.navigationBars.buttons.firstMatch.tap()
        ShellTabBar.tap(app, "AI 助手")
        show(again)
        again.tap()
        show(check)
        XCTAssertFalse(accept.isEnabled)
        check.tap()
        show(accept)
        XCTAssertTrue(accept.isEnabled)
        accept.tap()
        UIWait.until("同意登记完成，可以主动发送", ceiling: 12) {
            !accept.exists && self.element("agent.input").exists && self.element("agent.input").isEnabled
        }
        XCTAssertFalse(element("agent.message.user").exists)
        XCTAssertFalse(element("agent.message.assistant").exists)
        XCTAssertFalse(app.staticTexts["操作没有成功，请稍后再试"].exists)
        keep("ai-granted")
    }

    func testStreamingAnswerFeedbackReportAndGatedCardRequireUserActions() {
        start("existing")
        let orders = element("agent.chip.orders")
        show(orders)
        UIWait.until("会话恢复完成", ceiling: 10) { orders.isEnabled }
        XCTAssertFalse(app.staticTexts["操作没有成功，请稍后再试"].exists)
        orders.tap()
        let reply = app.staticTexts["你可以在订单页查看订单进度。"]
        XCTAssertTrue(reply.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["内容由 AI 生成"].exists)
        XCTAssertFalse(element("login.phone").exists)
        let like = app.buttons["有帮助"]
        show(like)
        like.tap()
        UIWait.until("反馈已记录", ceiling: 6) { like.isSelected }
        let report = app.buttons["举报"]
        show(report)
        XCTAssertGreaterThanOrEqual(report.frame.width, 44)
        XCTAssertGreaterThanOrEqual(report.frame.height, 44)
        keep("ai-reply")
        report.tap()
        let submit = app.buttons["提交举报"]
        let reason = app.buttons["内容不实或有误导"]
        show(reason)
        XCTAssertFalse(submit.isEnabled)
        reason.tap()
        show(submit)
        keep("ai-report")
        submit.tap()
        let reported = app.buttons["已举报"]
        XCTAssertTrue(reported.waitForExistence(timeout: 10))
        XCTAssertFalse(reported.isEnabled)
        XCTAssertFalse(element("login.phone").exists)
        let guide = element("agent.card.action")
        show(guide)
        guide.tap()
        XCTAssertTrue(element("login.phone").waitForExistence(timeout: 12), app.debugDescription)
    }
}

import XCTest

/// 冒烟（APP-02b 验收 2）：全新安装冷启动 → 首启弹窗；不同意 → 二次说明；仍不同意 → 基本模式页；
/// 【开启完整功能】→ 首启弹窗 → 同意 → Tab 外壳；再冷启动不弹。
/// `-CouliPrivacyPreset reset` 在闸门读取前清掉本机隐私决定（等同全新安装）。
/// 设置环境变量 TEST_RUNNER_COULI_SHOT_DIR 时另把截图写到该目录（设计稿比对用）。
@MainActor
final class PrivacyGateSmokeTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += arguments + ["-CouliHideDebugInfo", "1"]
        app.launchArguments.append("-CouliDebugRouteMarkers")
        app.launch()
        return app
    }

    func testFirstLaunchFlowToBasicModeThenConsent() {
        let app = launch(["-CouliPrivacyPreset", "reset"])
        let backdrop = app.descendants(matching: .any)["launch.backdrop"]
        XCTAssertTrue(app.staticTexts["个人信息保护提示"].waitForExistence(timeout: 30), "首启弹窗没有出现")
        XCTAssertFalse(ShellTabBar.bar(app).exists, "同意前不进 Tab")
        XCTAssertTrue(backdrop.exists)
        for link in ["privacy.link.privacy", "privacy.link.agreement", "privacy.link.collection", "privacy.link.sdk"] {
            XCTAssertTrue(app.descendants(matching: .any)[link].exists, link)
        }
        save(app, "LaunchPrivacy")

        app.buttons["不同意"].tap()
        XCTAssertTrue(app.staticTexts["温馨提示"].waitForExistence(timeout: 10), "二次说明没有出现")
        XCTAssertFalse(app.buttons["退出 App"].exists, "iOS 二次说明不给退出按钮")
        save(app, "LaunchSecondNotice")

        app.buttons["仍不同意"].tap()
        let notice = app.descendants(matching: .any)["basic.notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10), "没有进入基本模式页")
        XCTAssertTrue(ShellTabBar.bar(app).exists)
        XCTAssertTrue(app.buttons["basic.settings"].exists)
        save(app, "BasicMode")

        // 基本模式点需要同意的 Tab：重新弹首启弹窗；不同意 → 仍不同意 回到基本模式。
        app.buttons["我的"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["个人信息保护提示"].waitForExistence(timeout: 10))
        app.buttons["不同意"].tap()
        app.buttons["仍不同意"].tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 10))

        app.buttons["basic.enableFull"].tap()
        XCTAssertTrue(app.staticTexts["个人信息保护提示"].waitForExistence(timeout: 10))
        app.buttons["同意"].tap()
        let tabBar = ShellTabBar.bar(app)
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10))
        XCTAssertTrue(notice.waitForNonExistence(timeout: 10), "同意后离开基本模式")
        save(app, "HomeGuest")

        // 再冷启动：已同意当前版本，不弹。
        app.terminate()
        let again = launch([])
        XCTAssertTrue(ShellTabBar.bar(again).waitForExistence(timeout: 30))
        XCTAssertFalse(again.staticTexts["个人信息保护提示"].exists)
    }

    func testBasicModeColdStartDoesNotPromptAndSettingsOpens() {
        let app = launch(["-CouliPrivacyPreset", "basic"])
        XCTAssertTrue(app.descendants(matching: .any)["basic.notice"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.staticTexts["个人信息保护提示"].exists, "基本模式冷启动不自动弹")
        app.buttons["basic.settings"].tap()
        let placeholder = app.staticTexts.matching(identifier: "route.placeholder.name")
            .matching(NSPredicate(format: "label == %@", "Settings")).firstMatch
        XCTAssertTrue(placeholder.waitForExistence(timeout: 10))
    }

    func testBasicPrivacyCenterReopensPolicyAndStillDisagreeReturnsToBasic() {
        let app = launch(["-CouliPrivacyPreset", "basic", "-CouliFakeLoginServer", "-CouliUpdateReset", "1"])
        let notice = app.descendants(matching: .any)["basic.notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 30))
        app.buttons["basic.settings"].tap()
        let center = app.buttons["settings.row.privacy_center"]
        XCTAssertTrue(center.waitForExistence(timeout: 12))
        center.tap()
        let enable = app.buttons["privacy.enableFull"]
        XCTAssertTrue(enable.waitForExistence(timeout: 10))
        enable.tap()
        let first = app.staticTexts["个人信息保护提示"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(enable.waitForNonExistence(timeout: 3), "隐私弹窗下面的开关不应再响应操作与读屏")
        XCTAssertTrue(app.navigationBars.firstMatch.waitForNonExistence(timeout: 3))
        save(app, "PrivacyCenter-reconsider")
        app.descendants(matching: .any)["privacy.link.privacy"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["agreement.offline.privacy"].waitForExistence(timeout: 10))
        XCTAssertFalse(first.exists)
        app.navigationBars["隐私政策"].buttons.firstMatch.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertFalse(enable.exists)
        app.buttons["不同意"].tap()
        let decline = app.buttons["仍不同意"]
        XCTAssertTrue(decline.waitForExistence(timeout: 10))
        XCTAssertFalse(enable.exists)
        app.descendants(matching: .any)["privacy.link.agreement"].tap()
        let back = app.navigationBars["用户协议"].buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        XCTAssertFalse(decline.exists)
        back.tap()
        XCTAssertTrue(decline.waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertFalse(enable.exists)
        XCTAssertFalse(first.exists)
        save(app, "PrivacyCenter-second")
        decline.tap()
        XCTAssertTrue(notice.waitForExistence(timeout: 12))
        XCTAssertFalse(first.exists)
        XCTAssertFalse(elementOfLogin(in: app).exists)
    }

    func testBasicSettingsCanEnableFullModeWithoutLogin() {
        let app = launch(["-CouliPrivacyPreset", "basic", "-CouliFakeLoginServer", "-CouliUpdateReset", "1"])
        XCTAssertTrue(app.buttons["basic.settings"].waitForExistence(timeout: 30))
        app.buttons["basic.settings"].tap()
        let enable = app.buttons["settings.enableFull"]
        XCTAssertTrue(enable.waitForExistence(timeout: 10))
        enable.tap()
        let first = app.staticTexts["个人信息保护提示"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(enable.waitForNonExistence(timeout: 3), "弹窗下的设置按钮不能继续响应操作与读屏")
        app.buttons["同意"].tap()
        XCTAssertTrue(first.waitForNonExistence(timeout: 10))
        XCTAssertTrue(enable.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["settings.row.clear_cache"].waitForExistence(timeout: 10))
        XCTAssertFalse(elementOfLogin(in: app).exists)
    }

    func testBasicShellIsInertUntilFinalRefusal() {
        let app = launch(["-CouliPrivacyPreset", "basic", "-CouliFakeLoginServer", "-CouliUpdateReset", "1"])
        let settings = app.buttons["basic.settings"]
        let enable = app.buttons["basic.enableFull"]
        let bar = ShellTabBar.bar(app)
        XCTAssertTrue(enable.waitForExistence(timeout: 30))
        XCTAssertTrue(settings.isHittable)
        XCTAssertTrue(bar.exists)
        enable.tap()
        XCTAssertTrue(app.staticTexts["个人信息保护提示"].waitForExistence(timeout: 10))
        XCTAssertTrue(enable.waitForNonExistence(timeout: 3))
        XCTAssertFalse(settings.exists)
        XCTAssertFalse(bar.exists)
        app.buttons["不同意"].tap()
        let decline = app.buttons["仍不同意"]
        XCTAssertTrue(decline.waitForExistence(timeout: 6))
        XCTAssertFalse(bar.exists)
        XCTAssertFalse(enable.exists)
        decline.tap()
        XCTAssertTrue(enable.waitForExistence(timeout: 6))
        XCTAssertTrue(settings.isHittable)
        XCTAssertTrue(bar.exists)
        XCTAssertFalse(elementOfLogin(in: app).exists)
    }

    private func elementOfLogin(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["login.page"].firstMatch
    }

    func testAgreementLinkOpensThroughRouterAndDialogComesBack() {
        let app = launch(["-CouliPrivacyPreset", "reset"])
        XCTAssertTrue(app.staticTexts["个人信息保护提示"].waitForExistence(timeout: 30))
        // #24 test-change：首启必须能在断网时读到四份不同正文，仍须经 Router，系统返回后弹窗回来。
        let documents = [
            ("privacy", "privacy", "隐私政策"), ("agreement", "agreement", "用户协议"),
            ("collection", "collect_list", "个人信息收集清单"), ("sdk", "sdk_list", "第三方 SDK 共享清单"),
        ]
        for (link, type, title) in documents {
            let entry = app.descendants(matching: .any)["privacy.link." + link]
            XCTAssertTrue(entry.waitForExistence(timeout: 10))
            entry.tap()
            let page = app.descendants(matching: .any)["agreement.offline." + type]
            XCTAssertTrue(page.waitForExistence(timeout: 10), title)
            XCTAssertTrue(app.navigationBars[title].exists, title)
            XCTAssertTrue(app.staticTexts["agreement.version"].exists)
            XCTAssertFalse(app.descendants(matching: .any)["h5.container"].exists)
            XCTAssertFalse(ShellTabBar.bar(app).exists)
            save(app, "Agreement-" + type)
            let back = app.navigationBars[title].buttons.firstMatch
            XCTAssertTrue(back.isHittable)
            back.tap()
            XCTAssertTrue(app.staticTexts["个人信息保护提示"].waitForExistence(timeout: 10))
        }
    }

    /// 200% 字号（辅助字号 AX2 ≈ 194%）的首启弹窗：正文滚动、按钮固定可见。
    func testFirstLaunchDialogAtLargeText() {
        let app = launch([
            "-CouliPrivacyPreset", "reset",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
        ])
        XCTAssertTrue(app.staticTexts["个人信息保护提示"].waitForExistence(timeout: 30))
        let agree = app.buttons["同意"]
        XCTAssertTrue(agree.exists)
        XCTAssertTrue(agree.isHittable, "200% 字号下按钮仍可见可点")
        XCTAssertTrue(app.buttons["不同意"].isHittable)
        save(app, "LaunchPrivacy-200pct")
        app.swipeUp()
        save(app, "LaunchPrivacy-200pct-scrolled")
        XCTAssertTrue(agree.isHittable)
    }

    func testOfflineChapterNavigationAndReturnToTop() {
        let app = launch(["-CouliPrivacyPreset", "reset"])
        let privacy = app.descendants(matching: .any)["privacy.link.privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout: 20))
        privacy.tap()
        let menu = app.buttons["agreement.outline"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        let header = app.staticTexts["agreement.version"]
        XCTAssertTrue(header.isHittable)
        menu.tap()
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "agreement.jump."))
        XCTAssertTrue(choices.firstMatch.waitForExistence(timeout: 6))
        let choice = choices.element(boundBy: min(2, choices.count - 1))
        let chapter = choice.label
        XCTAssertFalse(chapter.isEmpty)
        choice.tap()
        let heading = app.staticTexts.matching(NSPredicate(format: "label == %@", chapter)).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertTrue(heading.isHittable)
        XCTAssertFalse(header.isHittable)
        save(app, "Agreement-chapter")
        menu.tap()
        let top = app.buttons["agreement.top"]
        XCTAssertTrue(top.waitForExistence(timeout: 5))
        top.tap()
        XCTAssertTrue(header.isHittable)
        XCTAssertFalse(app.descendants(matching: .any)["h5.container"].exists)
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

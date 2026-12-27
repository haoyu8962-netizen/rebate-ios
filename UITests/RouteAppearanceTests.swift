import XCTest

/// DSX-127。用调试服务逐页采集原生窗口。开启对比度审计后，系统标出的每一个节点都使测试失败。
@MainActor
final class RouteAppearanceTests: XCTestCase, WalletUITest {
    private let theme = ["-CouliFollowSystemAppearance", "YES", "-CouliHomeTestReset", "1"]
    private let member = ["-CouliStartTab", "me", "-CouliFakeMe", "me=normal"]
    private var running = false

    override func setUp() async throws {
        continueAfterFailure = false
        guard #available(iOS 17.0, *) else { throw XCTSkip("需要 iOS 17 的系统检查") }
        try XCTSkipUnless(ProcessInfo.processInfo.environment["COULI_CONTRAST_AUDIT"] == "1",
                          "外观检查需逐台切换模拟器浅深设置")
        running = true
    }

    override func tearDown() async throws {
        if running {
            resetFakeSession()
        }
    }

    private func inspect(_ app: XCUIApplication, _ scene: String, ready: String) throws {
        guard #available(iOS 17.0, *) else { return }
        let control = ready == "search.field" ? app.searchFields.firstMatch : element(app, ready)
        XCTAssertTrue(control.waitForExistence(timeout: 15), scene + " 没有展示 " + ready)
        // 系统可在转场完成前提供节点。等模态动画与底层的辅助功能树同步后再截屏。
        pause()
        try XCTContext.runActivity(named: "外观检查 " + scene) { _ in
            let view = XCTAttachment(screenshot: app.screenshot())
            view.name = "scene-" + scene
            view.lifetime = .keepAlways
            add(view)
            continueAfterFailure = true
            defer { continueAfterFailure = false }
            try app.performAccessibilityAudit(for: [.contrast]) { issue in
                // 一些系统裁图只有背景。记录夹具控件的标识、坐标和系统说明，便于区分相邻的元素。
                // 始终返回 false，由 XCTest 原样报告每一项失败。
                let element = issue.element
                let box = element?.frame ?? .null
                let detail = [scene, element?.identifier ?? "", String(describing: box), issue.detailedDescription]
                let node = XCTAttachment(string: detail.joined(separator: "\n"))
                node.name = "contrast-node-" + scene
                node.lifetime = .keepAlways
                self.add(node)
                return false
            }
        }
    }

    private func tap(_ app: XCUIApplication, _ name: String) {
        let button = element(app, name)
        for _ in 0..<5 where !button.waitForExistence(timeout: 1) || !button.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(button.isHittable, name)
        button.tap()
    }

    private func guest(_ consent: String = "consented", extra: [String] = [], ai: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = theme + ["-CouliPrivacyPreset", consent, "-CouliFakeLoginServer",
                                       "-CouliUpdateReset", "1", "-CouliHideDebugInfo", "1"] + extra
        if let ai {
            app.launchEnvironment["COULI_TEST_AGENT_ENTRY"] = "enabled"
            app.launchEnvironment["COULI_TEST_AGENT_CONVERSATION"] = ai
        }
        app.launch()
        return app
    }

    func testPrivacyLaunchAndBasicMode() throws {
        let app = guest("reset")
        try inspect(app, "Launch", ready: "privacy.link.privacy")
        app.buttons["不同意"].tap()
        try inspect(app, "LaunchSecond", ready: "仍不同意")
        app.buttons["仍不同意"].tap()
        try inspect(app, "BasicMode", ready: "basic.search")
        tap(app, "basic.search")
        try inspect(app, "BasicSearch", ready: "search.field")
    }

    func testLoginAndBindPhone() throws {
        let app = guest()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 25))
        ShellTabBar.tap(app, "订单")
        try inspect(app, "Login", ready: "login.phone")
        tap(app, "login.wechat")
        try inspect(app, "LoginConfirmation", ready: "login.confirm.agreement")
        app.buttons["同意并登录"].tap()
        try inspect(app, "BindPhone", ready: "bindPhone.skip")
    }

    func testForceUpdate() throws {
        let app = guest(extra: ["-CouliUpdateScenario", "force"])
        try inspect(app, "ForceUpdate", ready: "update.force.goStore")
    }

    func testShopping() throws {
        let app = launch(theme + ["-CouliFakeHome", "main"])
        try inspect(app, "Home", ready: "home.search")
        tap(app, "home.search")
        try inspect(app, "Search", ready: "search.field")
        search(app, "milk")
        try inspect(app, "SearchResults", ready: "search.card.0")
        element(app, "search.card.0").tapCardBody()
        try inspect(app, "ProductDetail", ready: "product.buy")
    }

    func testOrders() throws {
        let app = launch(theme + ["-CouliStartTab", "orders"])
        let row = "order.card.ord-3741234567890123456"
        try inspect(app, "OrderList", ready: row)
        element(app, row).tapCardBody()
        try inspect(app, "OrderDetail", ready: "orderDetail.product")
    }

    func testPersonalAndPrivacy() throws {
        let app = launch(theme + member)
        try inspect(app, "Me", ready: "me.wallet")
        tap(app, "me.settings")
        try inspect(app, "Settings", ready: "settings.page")
        tap(app, "settings.row.privacy_center")
        try inspect(app, "PrivacyCenter", ready: "privacy.page")
    }

    func testAboutAndNotifications() throws {
        var app = launch(theme + member)
        tap(app, "me.settings")
        tap(app, "settings.row.about")
        try inspect(app, "About", ready: "about.copy")
        app.terminate()
        app = launch(theme + member)
        tap(app, "me.settings")
        tap(app, "settings.row.notify")
        try inspect(app, "NotifySettings", ready: "notify.page")
    }

    func testWalletAndRecords() throws {
        let app = openWallet("", theme)
        try inspect(app, "Wallet", ready: "wallet.content")
        tapButton(app, "提现记录")
        try inspect(app, "WithdrawRecords", ready: "records.list")
        tap(app, "record.W2026101200001")
        try inspect(app, "WithdrawDetail", ready: "record.detail.W2026101200001")
    }

    func testWalletIdentityAndPayout() throws {
        var app = openWallet("realname=none", theme)
        tapButton(app, "提现")
        try inspect(app, "RealName", ready: "realname.submit")
        app.terminate()
        app = openWithdraw("payout=none", theme)
        tapId(app, "withdraw.guide.button")
        try inspect(app, "PayoutAccount", ready: "payout.save")
    }

    func testWithdrawalAndLaborDocument() throws {
        let app = openWithdraw("labor=unsigned", theme)
        try inspect(app, "Withdraw", ready: "withdraw.balance")
        typeAmount(app, "5")
        dismissKeyboard(app)
        tapId(app, "withdraw.guide.button")
        try inspect(app, "LaborAgreement", ready: "labor.sign")
    }

    func testRiskAndAppeal() throws {
        let app = launch(theme + [
            "-CouliStartTab",
            "me",
            "-CouliFakeMe",
            "me=frozen",
            "-CouliFakeWallet",
            "wallet=risk",
        ])
        tap(app, "me.wallet")
        tap(app, "wallet.risk")
        try inspect(app, "RiskNotice", ready: "risk.primary")
        tap(app, "risk.primary")
        try inspect(app, "Appeal", ready: "appeal.input")
    }

    func testAssistantDisclosure() throws {
        let app = guest(ai: "first")
        XCTAssertTrue(ShellTabBar.button(app, "AI 助手").waitForExistence(timeout: 20))
        ShellTabBar.tap(app, "AI 助手")
        try inspect(app, "AgentConsent", ready: "agent.consent.checked")
        XCTAssertFalse(element(app, "agent.consent.accept").isEnabled)
    }

    func testCopyAndReverifyPreviews() throws {
        var app = launch(theme + ["-CouliStartTab", "me", "-CouliFakeMe", "me=banned,copies=ready",
                                  "-CouliRouteAvailable", "DataCopy"])
        tap(app, "me.wallet")
        tap(app, "risk.copy")
        try inspect(app, "DataCopy", ready: "copy.download")
        app.terminate()
        app = openWithdraw("challenge=manual,at=rules", theme + ["-CouliRouteAvailable", "Reverify"])
        tapId(app, "reverify.open")
        try inspect(app, "Reverify", ready: "reverify.contact")
    }

    func testDiscoveryPreviews() throws {
        let allowed = ["-CouliRouteAvailable", "Favorites,HotRankList"]
        var app = launch(theme + allowed + ["-CouliFakeDiscovery", "managed"])
        ShellTabBar.tap(app, "我的")
        tap(app, "me.grid.favorites")
        try inspect(app, "Favorites", ready: "favorites.clear")
        app.terminate()
        app = launch(theme + allowed + ["-CouliFakeDiscovery", "category", "-CouliFakeHome", "rank_entry"])
        let hot = HomeUILaunch.labeled(app, "热销榜").firstMatch
        XCTAssertTrue(hot.waitForExistence(timeout: 10))
        hot.tap()
        try inspect(app, "HotRankList", ready: "discovery.row.0")
    }
}

extension RouteAppearanceTests {
    func testAuthorization() throws {
        var app = launch(theme + ["-CouliFakeTipsRead"])
        product(app, "tb:t-auth")
        tap(app, "product.buy")
        try inspect(app, "AuthSheet", ready: "purchase.authSheet")
        app.terminate()
        app = launch(theme + member)
        tap(app, "me.authManage")
        try inspect(app, "AuthManage", ready: "authManage.status.taobao")
    }

    func testJumpAndChangeConfirmation() throws {
        var app = launch(theme)
        product(app, "tb:t-ok")
        tap(app, "product.buy")
        try inspect(app, "JumpTip", ready: "purchase.jumpTip.go")
        app.terminate()
        app = launch(theme + ["-CouliFakeTipsRead"])
        product(app, "tb:t-price")
        tap(app, "product.buy")
        try inspect(app, "PriceChanged", ready: "purchase.dialog.cancel")
    }

    func testDeleteAccount() throws {
        let app = guest(extra: ["-CouliUpdateScenario", "force", "-CouliFakeTradeLoggedIn",
                                "-CouliFakeMe", "deletion=cooling"])
        tap(app, "update.force.deleteAccount")
        try inspect(app, "DeleteAccount", ready: "deletion.cancel")
    }

    func testAssistantAndReply() throws {
        let app = guest(ai: "existing")
        XCTAssertTrue(ShellTabBar.button(app, "AI 助手").waitForExistence(timeout: 20))
        ShellTabBar.tap(app, "AI 助手")
        let orders = element(app, "agent.chip.orders")
        UIWait.until("会话可用", ceiling: 15) { orders.exists && orders.isEnabled }
        try inspect(app, "AgentChat", ready: "agent.input")
        orders.tap()
        try inspect(app, "AgentReply", ready: "你可以在订单页查看订单进度。")
    }

    func testProductSharing() throws {
        let app = launch(theme + ["-CouliRouteAvailable", "ProductShare", "-CouliFakeTipsRead"])
        product(app, "tb:t-ok")
        tap(app, "product.share")
        try inspect(app, "ProductShare", ready: "share.save")
        let save = element(app, "share.save")
        for _ in 0..<4 where !save.isHittable {
            app.swipeUp()
        }
        UIWait.until("素材可供选择", ceiling: 10) { save.isHittable && save.isEnabled }
        try inspect(app, "ShareTiles", ready: "share.tile.0")
        tap(app, "share.tile.0")
        try inspect(app, "SharePreview", ready: "share.preview.save")
    }

    func testShareHub() throws {
        let app = launch(theme + ["-CouliFakeHome", "main", "-CouliFakeMe", "me=normal",
                                  "-CouliRouteAvailable", "ProductShare,ShareHub"])
        tap(app, "home.promo.ShareHub")
        try inspect(app, "ShareHub", ready: "hub.search")
    }

    func testTrustedWebView() throws {
        let app = launch(theme + ["-CouliTestWebPurchase", "-CouliStartTab", "me", "-CouliFakeTipsRead"])
        tap(app, "me.grid.help")
        try inspect(app, "WebPage", ready: "变价商品")
        tap(app, "变价商品")
        try inspect(app, "WebPriceChange", ready: "purchase.dialog.cancel")
    }

    func testInvitationEntry() throws {
        let app = launch(theme + ["-CouliStartTab", "me", "-CouliFakeMe", "me=backfill"])
        XCTAssertTrue(element(app, "me.inviteCode").waitForExistence(timeout: 15))
        try openTestLink(app, route: "InviteLink?code=K7M2QX")
        try inspect(app, "InviteBackfill", ready: "invite.backfill.input")
        XCTAssertEqual(app.textFields["invite.backfill.input"].value as? String, "K7M2QX")
    }

    func testSharedLanding() throws {
        let app = launch(theme + ["-CouliRouteAvailable", "LinkLanding", "-CouliFakeTipsRead"])
        try openTestLink(app, route: "LinkLanding?link_id=t-link-owner")
        try inspect(app, "LinkLanding", ready: "link.owner")
    }

    func testOfflineExternalPage() throws {
        // 外部深链只允许线上登记的主机。这里用本地可信页里的真实手势走站外跳转。
        let app = launch(theme + ["-CouliTestWebPurchase", "-CouliStartTab", "me", "-CouliFakeTipsRead"])
        tap(app, "me.grid.help")
        let link = app.links["站外链接"]
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        link.tap()
        XCTAssertTrue(app.staticTexts["outside.invalid"].waitForExistence(timeout: 15))
        try inspect(app, "ExternalPage", ready: "web.error.retry")
    }

    private func openTestLink(_ app: XCUIApplication, route: String) throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("需要系统打开链接") }
        let url = try XCTUnwrap(URL(string: "couli-debug://r/" + route))
        XCUIDevice.shared.system.open(url)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let confirm = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["打开", "Open"])).firstMatch
        if confirm.waitForExistence(timeout: 3) {
            confirm.tap()
        }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
    }
}

extension RouteAppearanceTests {
    func testOfflinePolicyAndContents() throws {
        let app = guest("reset")
        tap(app, "privacy.link.privacy")
        try inspect(app, "AgreementOffline", ready: "agreement.outline")
        tap(app, "agreement.outline")
        let chapters = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "agreement.jump."))
        XCTAssertTrue(chapters.firstMatch.waitForExistence(timeout: 6))
        try inspect(app, "AgreementOutline", ready: chapters.firstMatch.identifier)
    }

    func testLookupBeforeAnyPaste() throws {
        let app = guest()
        tap(app, "lookup.open")
        try inspect(app, "RebateLookup", ready: "lookup.input")
        XCTAssertFalse(element(app, "lookup.submit").isEnabled)
    }

    func testCodeEntryAndKeyboard() throws {
        let app = guest()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 25))
        ShellTabBar.tap(app, "订单")
        tap(app, "login.phone")
        app.textFields["login.phone"].typeText("13800005678")
        tap(app, "login.agreeCheckbox")
        tap(app, "login.getCode")
        let code = app.textFields["login.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.tap()
        code.typeText("48291")
        try inspect(app, "LoginCode", ready: "input.keyboard.done")
        XCTAssertEqual(code.value as? String, "48291")
    }
}

extension RouteAppearanceTests {
    func testPriceSheetAndError() throws {
        let app = launch(theme + ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        search(app, "milk")
        tap(app, "search.filter.price")
        try inspect(app, "PriceFilter", ready: "search.price.min")
        tap(app, "search.price.min")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        app.textFields["search.price.min"].typeText("100001")
        try inspect(app, "PriceFilterEditing", ready: "input.keyboard.done")
        tap(app, "search.price.confirm")
        try inspect(app, "PriceFilterError", ready: "search.price.invalid")
    }

    func testPhoneChangeAndKeyboard() throws {
        let app = launch(theme + member + ["-CouliFakeOAuth", "change=ok"])
        tap(app, "me.settings")
        tap(app, "settings.row.phone")
        try inspect(app, "PhoneChange", ready: "phoneChange.oldCode")
        tap(app, "phoneChange.getCode")
        tap(app, "phoneChange.oldCode")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        app.textFields["phoneChange.oldCode"].typeText("123456")
        try inspect(app, "PhoneChangeCode", ready: "input.keyboard.done")
        tap(app, "phoneChange.primary")
        try inspect(app, "PhoneChangeNew", ready: "phoneChange.newPhone")
    }
}

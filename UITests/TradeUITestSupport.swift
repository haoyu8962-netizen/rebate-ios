import XCTest

/// APP-06b 购买界面测试的公共操作（Debug 包 + 本机假服务 DebugFakeTrade）。
@MainActor
protocol TradeUITest: XCTestCase {}

extension TradeUITest {
    /// 收尾：冷启动一次只开假服务（会清掉本机会话），不把 `-CouliFakeTradeLoggedIn` 的假登录留给之后不走假服务的用例
    /// （如 UpdateSmokeTests 按游客走强更页的注销入口）。
    func resetFakeSession() {
        let app = XCUIApplication()
        app.launchArguments += ["-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1"]
        app.launch()
        _ = ShellTabBar.bar(app).waitForExistence(timeout: 30)
        app.terminate()
    }

    func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
            "-CouliHideDebugInfo", "1", "-CouliFakeTradeLoggedIn", "-CouliFakeTradeNoExternal",
        ] + extra
        app.launch()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30), "没有进入 Tab 外壳")
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    func search(_ app: XCUIApplication, _ keyword: String) {
        if !app.searchFields.firstMatch.exists {
            element(app, "home.search").tap()
        }
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "没有进搜索页")
        field.tap()
        if let value = field.value as? String, !value.isEmpty, value != "搜商品名，或粘贴商品链接" {
            app.searchFields.firstMatch.buttons.firstMatch.tap()
        }
        field.typeText(keyword)
        app.buttons["search.submit"].tap()
        XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 15), "没有结果")
    }

    /// 搜一个场景（如 tb:t-price）并进它的详情。
    func product(_ app: XCUIApplication, _ key: String) {
        search(app, key)
        element(app, "search.card.0").tapCardBody()
        XCTAssertTrue(element(app, "product.buy").waitForExistence(timeout: 10), "没有进详情")
    }

    /// 列表卡的购买按钮（卡内除口径 i 以外的按钮）。
    func cardBuy(_ app: XCUIApplication, _ index: Int) -> XCUIElement {
        let card = element(app, "search.card.\(index)")
        for _ in 0..<4 where !card.isHittable {
            app.swipeUp()
        }
        let buttons = card.buttons.matching(NSPredicate(format: "NOT (label CONTAINS %@)", "说明"))
        return buttons.element(boundBy: max(0, buttons.count - 1))
    }

    func requireShots() throws {
        guard let dir = ProcessInfo.processInfo.environment["COULI_SHOT_DIR"], !dir.isEmpty else {
            throw XCTSkip("只在设置 TEST_RUNNER_COULI_SHOT_DIR 时截图")
        }
    }

    func save(_ app: XCUIApplication, _ name: String) {
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["COULI_SHOT_DIR"], !dir.isEmpty {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }

    func pause(_ seconds: Double = 0.6) {
        Thread.sleep(forTimeInterval: seconds)
    }

    // MARK: - 冒烟（verify.sh 每次都跑）
}

@MainActor
protocol SearchResultsScrolling: XCTestCase {
    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement
}

extension SearchSmokeTests: SearchResultsScrolling {}
extension PlacementUITests: SearchResultsScrolling {}

extension SearchResultsScrolling {
    /// 卡片可见时，正文落点或说明按钮仍可能被底部常驻区遮挡。只在列表可见部分慢拖半屏，避免跳过目标。
    func reveal(_ app: XCUIApplication, _ target: XCUIElement, relativeY: CGFloat = 0.5, firstCard: Bool = false) {
        let list = element(app, "search.results")
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let footer = element(app, "search.disclaimerFooter")
        let viewport = list.frame
        let bottom = footer.exists ? min(viewport.maxY, footer.frame.minY) : viewport.maxY
        let height = bottom - viewport.minY
        XCTAssertGreaterThan(height, 0)
        let top = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        let upper = top.withOffset(CGVector(dx: 0, dy: height * 0.25))
        let lower = top.withOffset(CGVector(dx: 0, dy: height * 0.75))
        for step in 0...16 {
            let frame = target.exists ? target.frame : nil
            let tapY = frame.map { $0.minY + $0.height * relativeY }
            if let tapY, tapY > viewport.minY, tapY < bottom, target.isHittable {
                return
            }
            if step == 16 {
                break
            }
            // 首卡离开懒加载区后只能往顶部找，不能先向下翻。已测得落点时直接朝目标滚动。
            let forward = tapY.map { $0 > viewport.minY + height / 2 } ?? (!firstCard && step < 8)
            let (start, end) = forward ? (lower, upper) : (upper, lower)
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTFail("目标未进入可点击的结果区：\(target)")
    }
}

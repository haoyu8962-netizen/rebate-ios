import XCTest

/// 冒烟（APP-06a 验收 5.2）：Debug 包 + 本机假服务（`-CouliFakeLoginServer`，搜索与详情场景见 DebugFakeSearch）。
/// 首页搜索框 → Search → 输入关键词 → 结果 → 换 Tab、排序、筛选 → 进详情 → 购买（游客进登录，APP-06b）。顺带核对 A11yHitSearch 的命中区。
/// 设置环境变量 TEST_RUNNER_COULI_SHOT_DIR 时另跑设计稿比对的截图用例，把截图写到该目录。
@MainActor
final class SearchSmokeTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
            "-CouliHideDebugInfo", "1",
        ] + extra
        app.launch()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30), "没有进入 Tab 外壳")
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// 首页搜索框 → Search，输入关键词并搜索，等第一张卡（或给定元素）出现。
    private func search(_ app: XCUIApplication, _ keyword: String, waitFor id: String = "search.card.0") {
        if !app.textFields["search.field"].exists {
            element(app, "home.search").tap()
        }
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "没有进搜索页")
        field.tap()
        if let value = field.value as? String, !value.isEmpty, value != "搜商品名，或粘贴商品链接" {
            element(app, "search.clear").tap()
        }
        field.typeText(keyword)
        app.buttons["search.submit"].tap()
        XCTAssertTrue(element(app, id).waitForExistence(timeout: 15), "没有出现 \(id)")
    }

    private func assertHit(_ item: XCUIElement, _ name: String) {
        XCTAssertGreaterThanOrEqual(item.frame.width, 44, "\(name) 宽")
        XCTAssertGreaterThanOrEqual(item.frame.height, 44, "\(name) 高")
    }

    func testSmokeSearchTabsSortFilterDetail() {
        let app = launch()
        search(app, "milk")
        XCTAssertTrue(SegmentedTab.searchPlatform(app, "jd").exists)
        XCTAssertTrue(SegmentedTab.searchPlatform(app, "pdd").exists)
        // A11yHitSearch：返回、【搜索】、排序、筛选胶囊命中区不小于 44pt。平台切换已换系统分段（界面规则 ios.md §1），
        // 段高由系统定（约 32），不再按 44 量每段；只验段在、可点（外层容器 minHeight 44 由布局保证）。
        for id in ["search.back", "search.submit", "search.sort.relevance", "search.filter.coupon",
                   "search.filter.price"] {
            assertHit(element(app, id), id)
        }
        XCTAssertTrue(SegmentedTab.searchPlatform(app, "taobao").isHittable, "平台段「淘宝」可点")
        SegmentedTab.searchPlatform(app, "jd").tap()
        XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 10))
        element(app, "search.sort.final_price_asc").tap()
        XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 10))
        element(app, "search.filter.coupon").tap()
        XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 10))
        element(app, "search.card.0").tap()
        XCTAssertTrue(element(app, "product.buy").waitForExistence(timeout: 10), "没有进详情")
        // APP-06b：购买走 open 流程；游客 open 得 10001 → 登记购买待办并进登录页（BR-ID-10）。
        element(app, "product.buy").tap()
        XCTAssertTrue(element(app, "login.page").waitForExistence(timeout: 10), "游客购买没有进登录页")
    }

    private func requireShots() throws {
        guard let dir = ProcessInfo.processInfo.environment["COULI_SHOT_DIR"], !dir.isEmpty else {
            throw XCTSkip("只在设置 TEST_RUNNER_COULI_SHOT_DIR 时截图")
        }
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

    private func pause(_ seconds: Double = 0.6) {
        Thread.sleep(forTimeInterval: seconds)
    }

    func testShotsSearchStates() throws {
        try requireShots()
        let app = launch()
        element(app, "home.search").tap()
        XCTAssertTrue(app.textFields["search.field"].waitForExistence(timeout: 10))
        save(app, "SearchTyping-empty")
        search(app, "milk")
        pause()
        save(app, "Search")
        app.swipeUp()
        pause()
        save(app, "Search-2")
        for _ in 0..<4 {
            app.swipeUp()
        }
        XCTAssertTrue(element(app, "search.end").waitForExistence(timeout: 10))
        pause()
        save(app, "Search-3-end")
        app.swipeDown()
        app.swipeDown()
        app.swipeDown()
        app.swipeDown()
        openDisclaimer(app)
        pause()
        save(app, "SearchDisclaimerNote")
        app.buttons["知道了"].tap()
        SegmentedTab.searchPlatform(app, "jd").tap()
        XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 10))
        pause()
        save(app, "Search-tab-jd")
        element(app, "search.sort.final_price_asc").tap()
        pause()
        save(app, "Search-sort-price")
        element(app, "search.filter.coupon").tap()
        pause()
        save(app, "Search-filter-coupon")
        element(app, "search.filter.coupon").tap()
        element(app, "search.filter.price").tap()
        XCTAssertTrue(element(app, "search.price.min").waitForExistence(timeout: 5))
        save(app, "SearchFilterPrice")
        element(app, "search.price.min").tap()
        element(app, "search.price.min").typeText("10")
        element(app, "search.price.max").tap()
        element(app, "search.price.max").typeText("20")
        save(app, "SearchFilterPrice-filled")
        element(app, "search.price.confirm").tap()
        pause(1)
        save(app, "SearchFilterPrice-applied")
        app.terminate()
    }

    func testShotsSearchEdgeCases() throws {
        try requireShots()
        let app = launch()
        search(app, "none", waitFor: "search.empty")
        pause()
        save(app, "SearchEmpty")
        app.swipeUp()
        pause()
        save(app, "SearchEmpty-2")
        search(app, "fail", waitFor: "search.error")
        pause()
        save(app, "Search-error-trace6")
        search(app, "pageerr")
        for _ in 0..<5 {
            app.swipeUp()
        }
        XCTAssertTrue(element(app, "search.loadMoreError").waitForExistence(timeout: 10))
        pause()
        save(app, "Search-load-more-error-trace6")
        SegmentedTab.searchPlatform(app, "jd").tap()
        search(app, "disabled")
        pause(1.5)
        save(app, "Search-search-disabled")
        search(app, "states")
        pause()
        save(app, "Search-states")
        app.swipeUp()
        pause()
        save(app, "Search-states-2")
        app.swipeUp()
        pause()
        save(app, "Search-states-3")
        SegmentedTab.searchPlatform(app, "pdd").tap()
        XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 10))
        reveal(app, element(app, "search.card.5"))
        pause()
        save(app, "Search-pdd-amount-unknown")
        search(app, "slow", waitFor: "search.loading")
        save(app, "Search-loading")
        SegmentedTab.searchPlatform(app, "taobao").tap()
        XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 10))
        pause()
        save(app, "Search-slow-tab-switched")
        search(app, "busy", waitFor: "search.error")
        pause()
        save(app, "Search-rate-limited")
        app.terminate()
    }

    func testShotsProductStates() throws {
        try requireShots()
        let app = launch()
        search(app, "milk")
        element(app, "search.card.0").tap()
        XCTAssertTrue(element(app, "product.header").waitForExistence(timeout: 10))
        pause()
        save(app, "Product")
        app.swipeUp()
        pause()
        save(app, "Product-2")
        let states = [
            ("Product-no-rebate", "product.title", "保温杯"),
            ("Product-off-shelf-30141", "product.offShelf", ""),
            ("Product-ref-expired-30143", "product.refExpired", ""),
            ("Product-stale", "product.title", "洗衣凝珠"),
            ("Product-price-unavailable", "product.title", "卷纸"),
        ]
        for (index, state) in states.enumerated() {
            let (name, id, title) = state
            app.buttons["返回"].firstMatch.tap()
            if index == 0 {
                search(app, "states")
            }
            openCard(app, index)
            let detail = element(app, id)
            XCTAssertTrue(detail.waitForExistence(timeout: 10), "未进入对应详情状态：\(name)")
            if !title.isEmpty {
                XCTAssertTrue(detail.label.contains(title), "打开的商品不对：\(name)")
            }
            XCTAssertTrue(app.buttons["返回"].exists, "详情页可返回")
            pause(1)
            save(app, name)
        }
        app.terminate()
    }

    func testShotsLargeTextAndNarrow() throws {
        try requireShots()
        let variants: [([String], String)] = [
            (["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"], "AdaptLargeText200"),
            (["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"], "AdaptLargeTextMax"),
            (["-CouliDebugLayoutWidth", "320"], "AdaptNarrow"),
            (["-CouliDebugLayoutWidth", "320", "-UIPreferredContentSizeCategoryName",
              "UICTContentSizeCategoryAccessibilityL"], "AdaptNarrow320-200"),
        ]
        for (extra, prefix) in variants {
            let app = launch(extra)
            search(app, "milk")
            pause()
            save(app, prefix + "Search")
            app.swipeUp()
            pause()
            save(app, prefix + "Search-2")
            app.swipeDown()
            app.swipeDown()
            openDisclaimer(app)
            pause()
            save(app, prefix + "DisclaimerNote")
            app.buttons["知道了"].tap()
            openCard(app, 0)
            XCTAssertTrue(element(app, "product.header").waitForExistence(timeout: 10))
            pause()
            save(app, prefix + "Product")
            app.swipeUp()
            pause()
            save(app, prefix + "Product-2")
            app.terminate()
        }
    }
}

private extension SearchSmokeTests {
    func openCard(_ app: XCUIApplication, _ index: Int) {
        let card = element(app, "search.card.\(index)")
        reveal(app, card, relativeY: 0.1) // 与 tapCardBody 的点击位置一致
        card.tapCardBody()
    }

    func openDisclaimer(_ app: XCUIApplication) {
        let note = element(app, "search.card.0").buttons["价格与返利说明"].firstMatch
        reveal(app, note)
        note.tap()
        XCTAssertTrue(app.buttons["知道了"].waitForExistence(timeout: 5), "打开价格与返利说明")
    }

    /// 卡片可见时，正文落点或说明按钮仍可能被底部常驻区遮挡。只在列表可见部分慢拖半屏，避免跳过目标。
    func reveal(_ app: XCUIApplication, _ target: XCUIElement, relativeY: CGFloat = 0.5) {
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
            // 未创建的行先向后找，再反向找；已知位置时直接朝目标滚动。
            let forward = tapY.map { $0 > viewport.minY + height / 2 } ?? (step < 8)
            let (start, end) = forward ? (lower, upper) : (upper, lower)
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTFail("目标未进入可点击的结果区：\(target)")
    }
}

extension SearchSmokeTests {
    private func trend(_ app: XCUIApplication, card: Int = 0) -> XCUIElement {
        search(app, "milk")
        openCard(app, card)
        XCTAssertTrue(element(app, "product.header").waitForExistence(timeout: 10))
        let toggle = element(app, "trend.toggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        for _ in 0..<4 where !toggle.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(toggle.isHittable)
        assertHit(toggle, "价格走势")
        return toggle
    }

    func testPriceTrendSelectionAndFold() {
        let app = launch()
        let toggle = trend(app)
        XCTAssertEqual(toggle.label, "近 30 天券后价")
        let chart = element(app, "trend.chart")
        XCTAssertFalse(chart.exists)
        toggle.tap()
        XCTAssertTrue(chart.waitForExistence(timeout: 10))
        app.swipeUp()
        XCTAssertTrue(chart.isHittable)
        XCTAssertEqual(chart.value as? String, "2026-12-25  ¥47.9")
        XCTAssertTrue(element(app, "price_trend.current").label.contains("¥46.78"))
        XCTAssertTrue(element(app, "price_trend.mode").label.contains("¥49.9"))
        XCTAssertEqual(element(app, "trend.summary").label, "自 2026-11-28 以来我们记录到的价格：当前 ¥46.78，曾为 ¥44.9")
        save(app, "trend-loaded")
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.3)).tap()
        XCTAssertEqual(chart.value as? String, "2026-11-28  ¥52.9")
        save(app, "trend-selected")
        toggle.tap()
        XCTAssertFalse(chart.exists)
    }

    func testPriceTrendEmptyWithoutCoupon() {
        let app = launch()
        let toggle = trend(app, card: 1)
        XCTAssertEqual(toggle.label, "近 30 天价格")
        toggle.tap()
        XCTAssertTrue(element(app, "trend.empty").waitForExistence(timeout: 8))
        XCTAssertFalse(element(app, "price_trend.current").exists)
        XCTAssertFalse(element(app, "trend.note").exists)
        save(app, "trend-empty")
    }

    func testPriceTrendFailureDoesNotAffectPurchaseOrShowNoData() {
        let app = launch(["-CouliTrendError"])
        trend(app).tap()
        let retry = element(app, "trend.retry")
        XCTAssertTrue(retry.waitForExistence(timeout: 8))
        XCTAssertFalse(element(app, "trend.empty").exists)
        app.swipeUp()
        save(app, "trend-error")
        retry.tap()
        XCTAssertTrue(element(app, "trend.error").waitForExistence(timeout: 8))
        XCTAssertTrue(element(app, "product.buy").isEnabled)
    }

    func testPriceTrendOlderResponseShowsHistoryWithoutMode() {
        let app = launch(["-CouliTrendOldServer"])
        trend(app).tap()
        XCTAssertTrue(element(app, "trend.chart").waitForExistence(timeout: 8))
        XCTAssertFalse(element(app, "price_trend.current").exists)
        XCTAssertFalse(element(app, "price_trend.mode").exists)
        XCTAssertFalse(element(app, "trend.note").exists)
        XCTAssertTrue(element(app, "trend.source").exists)
    }
}

extension SearchSmokeTests {
    func testPriceTrendNarrowWithAccessibleText() {
        let app = launch(["-CouliDebugLayoutWidth", "320", "-UIPreferredContentSizeCategoryName",
                          "UICTContentSizeCategoryAccessibilityL"])
        trend(app).tap()
        let chart = element(app, "trend.chart")
        XCTAssertTrue(chart.waitForExistence(timeout: 10))
        for _ in 0..<5 where !chart.isHittable {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(chart.isHittable)
        XCTAssertLessThanOrEqual(chart.frame.width, 320)
        save(app, "trend-narrow")
    }
}

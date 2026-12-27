import XCTest

/// 冒烟（APP-06a 验收 5.2）：Debug 包 + 本机假服务（`-CouliFakeLoginServer`，搜索与详情场景见 DebugFakeSearch）。
/// 首页搜索框 → Search → 输入关键词 → 结果 → 换 Tab、排序、筛选 → 进详情 → 购买（游客进登录，APP-06b）。顺带核对 A11yHitSearch 的命中区。
/// 设置环境变量 TEST_RUNNER_COULI_SHOT_DIR 时另跑设计稿比对的截图用例，把截图写到该目录。
@MainActor
final class SearchSmokeTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
            "-CouliHideDebugInfo", "1",
        ] + extra
        app.launch()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30), "没有进入 Tab 外壳")
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// 首页搜索框 → Search，输入关键词并搜索，等第一张卡（或给定元素）出现。
    func search(_ app: XCUIApplication, _ keyword: String, waitFor id: String = "search.card.0") {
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
        // #24 test-change：返回用系统导航，继续量 44pt。平台段高由系统决定，单独验证可点。
        assertHit(app.navigationBars.buttons.firstMatch, "search.back")
        assertHit(app.buttons["search.submit"].firstMatch, "search.submit")
        for id in ["search.sort.menu", "search.filter.coupon", "search.filter.price"] {
            assertHit(element(app, id), id)
        }
        XCTAssertTrue(SegmentedTab.searchPlatform(app, "taobao").isHittable, "平台段「淘宝」可点")
        SegmentedTab.searchPlatform(app, "jd").tap()
        XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 10))
        SearchSortMenu.selectPriceAscending(in: app)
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

    private func pause(_ seconds: Double = 0.6) {
        Thread.sleep(forTimeInterval: seconds)
    }

    func testShotsSearchStates() throws {
        try requireShots()
        let app = launch()
        element(app, "home.search").tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10))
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
        SearchSortMenu.selectPriceAscending(in: app)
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
            // #24 test-change BR-PRICE-08：首张有效卡有返利且图片 404，无返利卡不得出现在检索列表。
            ("Product-image-failed", "product.title", "保温杯"),
            ("Product-off-shelf-30141", "product.stopped.reason", "商品已下架"),
            ("Product-ref-expired-30143", "product.refExpired", ""),
            ("Product-stale", "product.title", "洗衣凝珠"),
            ("Product-price-unavailable", "product.title", "卷纸"),
        ]
        for (index, state) in states.enumerated() {
            let (name, id, title) = state
            app.productBack.tap()
            if index == 0 {
                search(app, "states")
            }
            // #24 test-change D-31、BR-PRICE-14：首次下架不再出灰卡，返回时同会话已移除该商品。
            openCard(app, index > 1 ? index - 1 : index)
            let detail = element(app, id)
            XCTAssertTrue(detail.waitForExistence(timeout: 10), "未进入对应详情状态：\(name)")
            if id == "product.stopped.reason" {
                XCTAssertEqual(element(app, "product.stopped.similar").label, "用商品名搜索")
                XCTAssertFalse(element(app, "product.stopped.title").exists)
                XCTAssertFalse(element(app, "product.buy").exists)
            }
            if !title.isEmpty {
                XCTAssertTrue(detail.label.contains(title), "打开的商品不对：\(name)")
            }
            XCTAssertTrue(app.productBack.isHittable, "详情页可返回")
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

extension SearchSmokeTests {
    func openCard(_ app: XCUIApplication, _ index: Int) {
        let card = element(app, "search.card.\(index)")
        reveal(app, card, relativeY: 0.1, firstCard: index == 0) // 与 tapCardBody 的点击位置一致
        card.tapCardBody()
    }

    func openDisclaimer(_ app: XCUIApplication) {
        let note = element(app, "search.card.0").buttons["价格与返利说明"].firstMatch
        reveal(app, note, firstCard: true)
        note.tap()
        XCTAssertTrue(app.buttons["知道了"].waitForExistence(timeout: 5), "打开价格与返利说明")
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

/// #24 test-change：排序改为系统菜单。核对默认项、菜单内四个真实选项、选完后的按钮名称和可操作范围。
@MainActor
enum SearchSortMenu {
    static let currentPrice = "券后价从低到高"

    static func control(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["search.sort.menu"].firstMatch
    }

    static func selectPriceAscending(in app: XCUIApplication) {
        let menu = control(app)
        XCTAssertTrue(menu.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(menu.label, "综合排序")
        XCTAssertTrue(menu.isHittable)
        menu.tap()
        let choice = app.buttons[currentPrice].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 6), app.debugDescription)
        for title in ["综合排序", "销量", currentPrice, "返利从高到低"] {
            XCTAssertTrue(app.buttons[title].firstMatch.exists, title)
        }
        choice.tap()
        UIWait.until("排序按钮显示已选项目") { menu.exists && menu.label == currentPrice && menu.isHittable }
    }
}

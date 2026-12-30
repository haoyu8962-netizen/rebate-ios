import XCTest

@MainActor
final class SearchWordsUITests: XCTestCase, TradeUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    private func start() -> XCUIApplication {
        let app = launch(["-CouliFakeSearchWords", "1"])
        let home = element(app, "home.search")
        XCTAssertTrue(home.waitForExistence(timeout: 12))
        XCTAssertFalse(home.label.contains("秋冬水杯"))
        home.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        UIWait.until("搜索页应用配置的提示", ceiling: 8) {
            field.placeholderValue == "秋冬水杯" || (field.value as? String) == "秋冬水杯"
        }
        return app
    }

    func testDefaultWordRemainsPlaceholderAndLocalPrefixPickSearchesGoods() {
        let app = start()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(app.buttons["Milk tea"].waitForExistence(timeout: 6))
        save(app, "search-words")
        XCTAssertFalse(app.searchFields.firstMatch.buttons.firstMatch.exists)
        field.tap()
        field.typeText("mi")
        let first = element(app, "search.suggestion.0")
        XCTAssertTrue(first.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(first.label, "Milk tea")
        XCTAssertEqual(element(app, "search.suggestion.1").label, "Milk coffee")
        XCTAssertFalse(app.buttons["木质杯架"].exists)
        save(app, "search-suggest")
        first.tap()
        XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "product.buy").exists)
        XCTAssertEqual(field.value as? String, "Milk tea")
    }

    func testExplicitExactKeywordCanOpenMatchingProduct() {
        let app = start()
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("  MILK TEA ")
        app.buttons["search.submit"].tap()
        XCTAssertTrue(element(app, "product.buy").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(element(app, "search.card.0").exists)
        save(app, "search-shortcut")
    }

    func testInvalidAndUnionTargetsFallBackToNormalSearch() {
        let app = start()
        let field = app.searchFields.firstMatch
        for word in ["badtarget", "coupon"] {
            field.tap()
            if app.searchFields.firstMatch.buttons.firstMatch.exists {
                app.searchFields.firstMatch.buttons.firstMatch.tap()
            }
            field.typeText(word)
            app.buttons["search.submit"].tap()
            XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(field.value as? String, word)
        }
    }
}

extension SearchSmokeTests {
    // #24 test-change：真实键盘提交，验证收键盘不会清掉当前结果的关键词，原生侧滑可以回首页。
    func testSystemSearchKeyboardAndEdgeBack() {
        let app = launch()
        defer { app.terminate() }
        element(app, "home.search").tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("milk\n")
        XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 12))
        XCTAssertEqual(field.value as? String, "milk")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        save(app, "Search-keyboard-result")
        app.swipeFromLeadingEdge()
        XCTAssertTrue(element(app, "home.search").waitForExistence(timeout: 8))
        XCTAssertFalse(field.exists)
    }

    // #24 test-change：系统清除图标的可见边界小于实际触控区，直接点击 44pt 区域的四角。
    func testSearchClearsOnlyDuringEditingAndRetainsSubmittedKeyword() {
        let app = launch()
        defer { app.terminate() }
        search(app, "milk")
        let field = app.searchFields.firstMatch
        let clear = field.buttons.firstMatch
        UIWait.until("已提交搜索词保留，非编辑状态不清除") {
            field.value as? String == "milk" && !clear.exists
        }
        field.tap()
        for delta in [CGVector(dx: -21, dy: -21), CGVector(dx: 21, dy: 21),
                      CGVector(dx: -21, dy: 21), CGVector(dx: 21, dy: -21)] {
            if !clear.exists {
                field.typeText("milk")
            }
            XCTAssertTrue(clear.waitForExistence(timeout: 4))
            XCTAssertTrue(clear.isHittable)
            let center = clear.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            center.withOffset(delta).tap()
            UIWait.until("图标外围可以清空且不触发第二次搜索") {
                !clear.exists && app.buttons["milk"].exists && !app.buttons["search.submit"].exists
            }
        }
    }

    // #24 test-change：改词中取消不提交，不丢平台、有券开关和列表位置。
    func testSystemSearchCancelEditReturnsToSameResults() {
        let app = launch()
        defer { app.terminate() }
        search(app, "milk")
        let coupon = element(app, "search.filter.coupon")
        let card = element(app, "search.card.0")
        SegmentedTab.searchPlatform(app, "jd").tap()
        UIWait.until("切换到京东") {
            SegmentedTab.searchPlatformSelected(app, "jd") && coupon.isHittable && card.exists
        }
        coupon.tap()
        UIWait.until("只看有券已生效") { coupon.value as? String == "1" && card.exists }
        let original = card.frame
        let field = app.searchFields.firstMatch
        field.tap()
        field.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["milk"].waitForExistence(timeout: 5))
        XCTAssertFalse(card.exists)
        save(app, "Search-edit-history")
        field.typeText("never submit")
        XCTAssertFalse(coupon.exists, "编辑时读屏不应落到下方筛选项")
        XCTAssertEqual(app.buttons.matching(identifier: "search.submit").count, 1, "编辑和结果页只读一个提交按钮")
        let cancel = app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@", ["关闭", "取消"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 4), app.debugDescription)
        cancel.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, "milk")
        XCTAssertTrue(SegmentedTab.searchPlatformSelected(app, "jd"))
        XCTAssertEqual(coupon.value as? String, "1")
        XCTAssertEqual(card.frame.minY, original.minY, accuracy: 2)
        save(app, "Search-cancel-edit")
    }
}

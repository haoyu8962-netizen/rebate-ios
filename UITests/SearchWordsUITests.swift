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
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        UIWait.until("搜索页应用配置的提示", ceiling: 8) {
            field.placeholderValue == "秋冬水杯" || (field.value as? String) == "秋冬水杯"
        }
        return app
    }

    func testDefaultWordRemainsPlaceholderAndLocalPrefixPickSearchesGoods() {
        let app = start()
        let field = app.textFields["search.field"]
        XCTAssertTrue(app.buttons["Milk tea"].waitForExistence(timeout: 6))
        save(app, "search-words")
        XCTAssertFalse(element(app, "search.clear").exists)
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
        let field = app.textFields["search.field"]
        field.tap()
        field.typeText("  MILK TEA ")
        app.buttons["search.submit"].tap()
        XCTAssertTrue(element(app, "product.buy").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(element(app, "search.card.0").exists)
        save(app, "search-shortcut")
    }

    func testInvalidAndUnionTargetsFallBackToNormalSearch() {
        let app = start()
        let field = app.textFields["search.field"]
        for word in ["badtarget", "coupon"] {
            field.tap()
            if element(app, "search.clear").exists {
                element(app, "search.clear").tap()
            }
            field.typeText(word)
            app.buttons["search.submit"].tap()
            XCTAssertTrue(element(app, "search.card.0").waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(field.value as? String, word)
        }
    }
}

import UIKit
import XCTest

/// 真正点系统粘贴控件，使用独立测试模拟器和本机样例响应。计数器不记录正文。
@MainActor
final class SearchFieldPasteUITests: XCTestCase {
    private let app = XCUIApplication()
    private let link = "https://e.tb.cn/h.Demo01"
    private var field: XCUIElement {
        app.searchFields.firstMatch
    }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        app.terminate()
        UIPasteboard.general.string = ""
    }

    private func open(_ flags: [String] = [], privacy: String = "consented") {
        UIPasteboard.general.string = "sample"
        app.launchArguments = [
            "-CouliPrivacyPreset", privacy, "-CouliFakeLoginServer", "-CouliHideDebugInfo", "1",
            "-CouliUpdateReset", "1", "-CouliHomeTestReset", "1", "-CouliClipboardDiagnostics",
        ] + flags
        app.launch()
        let entry = item(privacy == "basic" ? "basic.search" : "home.search")
        XCTAssertTrue(entry.waitForExistence(timeout: 20))
        if privacy == "basic" {
            XCTAssertEqual(entry.label, "搜索商品")
        }
        entry.tap()
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func evidence(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func verifyParse(_ count: Int) {
        let counters = item("clipboard.debug")
        XCTAssertTrue(counters.waitForExistence(timeout: 5))
        XCTAssertTrue(counters.label.contains("parse=\(count) writes=0"), counters.label)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists)
    }

    private func fill(_ text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["search.submit"].firstMatch.exists)
        UIPasteboard.general.string = text
        let control = item("clipboard.searchPaste")
        XCTAssertTrue(control.waitForExistence(timeout: 6))
        XCTAssertTrue(control.isHittable)
        let count = UIPasteboard.general.changeCount
        control.tap()
        UIWait.until("只填搜索框") { self.field.value as? String == text }
        XCTAssertFalse(control.exists)
        XCTAssertTrue(field.buttons.firstMatch.exists)
        XCTAssertTrue(app.buttons["search.submit"].firstMatch.exists)
        XCTAssertFalse(item("search.card.0").exists)
        XCTAssertFalse(item("clipboard.cardList").exists)
        XCTAssertFalse(item("product.buy").exists)
        XCTAssertEqual(UIPasteboard.general.changeCount, count)
        verifyParse(0)
    }

    func testLinkOnlyParsedOnSubmitAndOpensOneProduct() {
        open()
        XCTAssertTrue(item("clipboard.searchPaste").waitForExistence(timeout: 12))
        evidence("search-paste-empty")
        fill(link + "?tk=slow")
        evidence("search-paste-filled")
        app.buttons["search.submit"].firstMatch.tap()
        XCTAssertTrue(item("search.recognizing").waitForExistence(timeout: 3))
        XCTAssertFalse(field.isEnabled)
        // #24 test-change：控件进入原生工具栏后，检查按钮本身，避免命中外层容器。
        let submit = app.buttons["search.submit"].firstMatch
        XCTAssertTrue(submit.exists)
        XCTAssertFalse(submit.isEnabled, app.debugDescription)
        evidence("search-paste-parsing")
        XCTAssertTrue(item("product.buy").waitForExistence(timeout: 15))
        verifyParse(1)
    }

    func testMaterialSubmitsOnlyTwoDistinctProductsAndStaysOnSearch() {
        open()
        let first = link + "?tk=batch"
        let input = "【线报】「牛奶」 " + first + " 包邮 https://item.jd.com/123.html " + first
        fill(input)
        app.buttons["search.submit"].firstMatch.tap()
        XCTAssertTrue(item("clipboard.cardList").waitForExistence(timeout: 12))
        XCTAssertTrue(item("clipboard.card.0").exists)
        XCTAssertTrue(item("clipboard.card.1").exists)
        XCTAssertFalse(item("clipboard.card.2").exists)
        XCTAssertFalse(item("product.buy").exists)
        evidence("search-paste-material-two")
        item("clipboard.cards.close").tap()
        UIWait.until("关闭查返利列表回到原输入框") { self.field.isHittable }
        XCTAssertEqual(field.value as? String, input)
        verifyParse(1)
    }

    func testResultCardOpensOnlyAfterTapAndReturnsToInput() {
        open()
        let input = link + "?tk=batch https://item.jd.com/123.html"
        fill(input)
        app.buttons["search.submit"].firstMatch.tap()
        let card = item("clipboard.card.0")
        XCTAssertTrue(card.waitForExistence(timeout: 12))
        XCTAssertTrue(item("clipboard.card.1").exists)
        XCTAssertFalse(item("product.buy").exists)
        card.tapCardBody()
        XCTAssertTrue(item("product.buy").waitForExistence(timeout: 10))
        XCTAssertFalse(item("clipboard.cardList").exists)
        app.productBack.tap()
        UIWait.until("回到发起页，不重复解析") { self.field.isHittable }
        XCTAssertEqual(field.value as? String, input)
        XCTAssertFalse(item("clipboard.cardList").exists)
        verifyParse(1)
    }

    func testInviteOnlyPromptsAfterSubmitAndDismissesWithoutLogin() {
        open()
        // 24 小时同文去重跨启动保留。每轮使用独立的邀请文案，保留真实的提示记录。
        let invitation = "好友邀请码 K7M2QX \(UUID().uuidString)"
        fill(invitation)
        XCTAssertFalse(item("clipboard.invitePrompt").exists)
        app.buttons["search.submit"].firstMatch.tap()
        XCTAssertTrue(item("clipboard.invite.confirm").waitForExistence(timeout: 8))
        XCTAssertTrue(item("clipboard.invite.close").isHittable)
        evidence("search-paste-invite-confirm")
        item("clipboard.invite.close").tap()
        UIWait.until("关闭不绑定") { !self.item("clipboard.invite.confirm").exists }
        XCTAssertEqual(field.value as? String, invitation)
        XCTAssertFalse(item("product.buy").exists)
        verifyParse(0)
    }

    func testMaterialWithoutSupportedProductNeverSendsTextOrStartsSearch() {
        open()
        fill("【线报】今天仅限两件")
        app.buttons["search.submit"].firstMatch.tap()
        XCTAssertTrue(item("clipboard.unrecognized").waitForExistence(timeout: 8))
        XCTAssertFalse(item("search.card.0").exists)
        XCTAssertFalse(item("clipboard.invitePrompt").exists)
        item("clipboard.searchByName").tap()
        XCTAssertTrue(item("clipboard.searchPaste").waitForExistence(timeout: 5))
        XCTAssertFalse(item("search.card.0").exists)
        verifyParse(0)
    }

    func testPlainTextSearchAndClearDoNotTriggerParser() {
        open()
        fill(link)
        field.buttons.firstMatch.tap()
        fill("milk tea")
        app.buttons["search.submit"].firstMatch.tap()
        XCTAssertTrue(item("search.card.0").waitForExistence(timeout: 12))
        XCTAssertEqual(field.value as? String, "milk tea")
        XCTAssertFalse(item("clipboard.searchPaste").exists)
        verifyParse(0)
    }

    func testExternalServerRejectAndSearchByProductNameKeepLinkOutOfKeyword() {
        open()
        fill("「牛奶」 " + link + "?tk=unsupported")
        app.buttons["search.submit"].firstMatch.tap()
        XCTAssertTrue(item("clipboard.searchByName").waitForExistence(timeout: 10))
        evidence("search-paste-unsupported")
        verifyParse(1)
        item("clipboard.searchByName").tap()
        XCTAssertTrue(item("search.card.0").waitForExistence(timeout: 12))
        XCTAssertEqual(field.value as? String, "牛奶")
        XCTAssertFalse(item("clipboard.unrecognized").exists)
    }

    func testClearHistoryCanCancelAndMustConfirmBeforeRemoving() {
        open()
        fill("mint latte")
        app.buttons["search.submit"].firstMatch.tap()
        XCTAssertTrue(item("search.card.0").waitForExistence(timeout: 12))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(item("home.search").waitForExistence(timeout: 10))
        item("home.search").tap()
        let word = app.buttons["mint latte"]
        XCTAssertTrue(word.waitForExistence(timeout: 12))
        let clear = item("search.history.clear")
        clear.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts["清空搜索历史？"].exists)
        XCTAssertTrue(alert.staticTexts["清空后不能恢复"].exists)
        evidence("search-history-confirm")
        alert.buttons["取消"].tap()
        XCTAssertTrue(word.waitForExistence(timeout: 6))
        clear.tap()
        alert.buttons["清空"].tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
        XCTAssertFalse(word.exists)
    }

    func testLargeTypePasteAndClearRetainReachableControls() {
        open(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let paste = item("clipboard.searchPaste")
        XCTAssertTrue(paste.waitForExistence(timeout: 6))
        XCTAssertGreaterThanOrEqual(paste.frame.minY, field.frame.maxY)
        evidence("search-large-empty")
        fill("milk")
        XCTAssertTrue(field.buttons.firstMatch.isHittable)
        XCTAssertTrue(app.buttons["search.submit"].firstMatch.isHittable)
        evidence("search-large-filled")
    }

    func testBasicModeOnlyOffersPlainSearchAndNoClipboardEntry() {
        open(privacy: "basic")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertFalse(item("clipboard.searchPaste").exists)
        XCTAssertTrue(field.placeholderValue == "搜索商品" || (field.value as? String) == "搜索商品")
        evidence("search-basic")
        field.tap()
        field.typeText("milk")
        app.buttons["search.submit"].firstMatch.tap()
        XCTAssertTrue(item("search.card.0").waitForExistence(timeout: 12))
        verifyParse(0)
    }

    func testNoSearchProviderHasBackAndLookupWithoutFieldOrFilters() {
        open(["-CouliFakeSearchAllOff"])
        XCTAssertTrue(item("search.unavailable").waitForExistence(timeout: 15))
        XCTAssertFalse(field.exists)
        XCTAssertFalse(app.buttons["search.submit"].firstMatch.exists)
        XCTAssertFalse(item("search.tabs").exists)
        XCTAssertFalse(item("search.sort.menu").exists)
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.isHittable)
        XCTAssertTrue(app.staticTexts["粘贴链接查返利"].exists)
        UIPasteboard.general.string = link
        evidence("search-all-disabled")
        verifyParse(0)
        item("clipboard.searchLookup").tap()
        XCTAssertTrue(item("clipboard.card.0").waitForExistence(timeout: 10))
        XCTAssertFalse(item("product.buy").exists)
        evidence("search-disabled-sheet")
    }
}

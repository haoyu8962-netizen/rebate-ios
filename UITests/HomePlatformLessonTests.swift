import UIKit
import XCTest

/// 平台教程只解释步骤。显式去查返利也必须等用户再操作才读粘贴板。
@MainActor
final class HomePlatformLessonTests: HomeVisualUITestCase {
    private var close: XCUIElement {
        element("home.lesson.close")
    }

    private var lookup: XCUIElement {
        element("home.lesson.lookup")
    }

    private var search: XCUIElement {
        element("home.lesson.search")
    }

    private func show(_ code: String = "taobao") throws {
        let platform = try reveal("home.platform." + code)
        assertHit(platform)
        platform.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 7))
        assertHit(close)
        assertHit(lookup)
        assertHit(search)
        XCTAssertLessThanOrEqual(close.frame.maxY, lookup.frame.minY)
        XCTAssertLessThanOrEqual(lookup.frame.maxY, search.frame.minY)
        XCTAssertLessThanOrEqual(search.frame.maxY, app.frame.maxY)
    }

    private func capture(_ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["COULI_SHOT_DIR"], !dir.isEmpty else { return }
        let file = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: file)
    }

    private func assertHome(_ initial: Diagnostics) throws {
        UIWait.until("回到平台栏") { !self.close.exists && self.element("home.platform.taobao").isHittable }
        XCTAssertFalse(element("lookup.paste").exists)
        XCTAssertFalse(app.searchFields.firstMatch.exists)
        let after = try diagnostics()
        XCTAssertEqual(after.clipboardReads, initial.clipboardReads)
        XCTAssertEqual(after.parseRequests, initial.parseRequests)
        XCTAssertEqual(after.unexpectedRequests, 0)
    }

    func testCloseSwipeAndOpenLookupWithoutReading() throws {
        try launch()
        let initial = try diagnostics()
        try show()
        try capture("Home-platform")
        close.tap()
        try assertHome(initial)
        try show()
        let start = close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        try assertHome(initial)
        try show()
        lookup.tap()
        XCTAssertTrue(element("lookup.paste").waitForExistence(timeout: 8))
        XCTAssertFalse(element("lookup.submit").isEnabled)
        XCTAssertFalse(close.exists)
        element("lookup.close").tap()
        try assertHome(initial)
    }

    func testSearchAfterDismissal() throws {
        try launch()
        try show("jd")
        search.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertFalse(close.exists)
        XCTAssertFalse(element("lookup.paste").exists)
        XCTAssertTrue(field.isHittable)
        field.tap()
        field.typeText("milk\n")
        UIWait.until("从京东教程进入搜索，结果定位到京东") {
            SegmentedTab.searchPlatformSelected(self.app, "jd")
        }
        try capture("Home-platform-jd")
    }

    func testLargeTextReachesEveryAction() throws {
        try launch(.standard(width: 320, category: "accessibilityExtraLarge"))
        let initial = try diagnostics()
        try show()
        try capture("Home-platform-large")
        let last = element("home.lesson.step.4")
        XCTAssertTrue(last.waitForExistence(timeout: 4))
        for _ in 0..<5 {
            if last.frame.maxY <= lookup.frame.minY, last.frame.minY >= close.frame.maxY {
                break
            }
            let center = close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let space = lookup.frame.minY - close.frame.maxY
            let bottom = center.withOffset(CGVector(dx: -100, dy: space * 0.9))
            let top = center.withOffset(CGVector(dx: -100, dy: space * 0.2))
            bottom.press(forDuration: 0.07, thenDragTo: top, withVelocity: .fast, thenHoldForDuration: 0)
        }
        XCTAssertGreaterThanOrEqual(last.frame.minY, close.frame.maxY)
        XCTAssertLessThanOrEqual(last.frame.maxY, lookup.frame.minY)
        XCTAssertTrue(last.label.contains("结算进度"))
        assertHit(lookup)
        assertHit(search)
        try capture("Home-platform-last")
        close.tap()
        try assertHome(initial)
    }
}

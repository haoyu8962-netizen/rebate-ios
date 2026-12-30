import UIKit
import XCTest

extension PayoutVisualUITests {
    /// 放大字体后须可滚到勾选行。下拉、勾选都不代表同意提交，暂不认证保留用户已填内容。
    func testLargeConsentRequiresExplicitChoice() throws {
        let app = try launchThroughWallet("realname=none", extra: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
        ])
        defer { app.terminate() }
        XCTAssertTrue(node(app, "realname.page").waitForExistence(timeout: 15))
        try requireLog(app)
        fill(app, "realname.field.name", "ceshi")
        dismissKeyboard(app)
        fill(app, "realname.field.id_no", "110101199001011230")
        dismissKeyboard(app)
        let before = log(app).count
        node(app, "realname.submit").tap()
        let cancel = node(app, "realname.consent.cancel")
        let okay = node(app, "realname.consent.ok")
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        XCTAssertFalse(okay.isEnabled)
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.09))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.96))
        top.press(forDuration: 0.1, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        UIWait.until("向下拉不能关闭同意页") { cancel.exists && cancel.isHittable }
        let check = node(app, "realname.consent.check")
        scrollToCheck(app, check, okay)
        XCTAssertFalse(check.isSelected)
        check.tap()
        UIWait.until("勾选后允许用户主动提交") { check.isSelected && okay.isEnabled }
        XCTAssertTrue(cancel.isHittable)
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertEqual(entries(app, after: before).filter { $0.hasPrefix("backend:") }, [], "暂不认证零提交")
        XCTAssertEqual(shown(node(app, "realname.field.name")), "ceshi")
        XCTAssertEqual(shown(node(app, "realname.field.id_no")), "110101199001011230")
    }

    private func scrollToCheck(_ app: XCUIApplication, _ check: XCUIElement, _ okay: XCUIElement) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.64))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
        for _ in 0..<5 {
            if check.isHittable, check.frame.maxY <= okay.frame.minY {
                break
            }
            start.press(forDuration: 0.1, thenDragTo: end)
        }
        XCTAssertTrue(check.isHittable)
        XCTAssertLessThanOrEqual(check.frame.maxY, okay.frame.minY)
    }
}

import XCTest

extension SearchSmokeTests {
    private func feedbackPage(_ options: [String] = []) -> XCUIApplication {
        let app = launch(options)
        search(app, "milk")
        openCard(app, 0)
        XCTAssertTrue(element(app, "product.header").waitForExistence(timeout: 10))
        app.swipeUp()
        return app
    }

    private func openFeedback(_ app: XCUIApplication) {
        let entry = element(app, "product.feedback")
        XCTAssertTrue(entry.waitForExistence(timeout: 6))
        for _ in 0..<4 where !entry.isHittable {
            app.swipeUp()
        }
        XCTAssertGreaterThanOrEqual(entry.frame.height, 44)
        entry.tap()
        XCTAssertTrue(element(app, "feedback.submit").waitForExistence(timeout: 6))
    }

    func testFeedbackSubmitAfterDisconnectPreservesDraft() {
        let app = feedbackPage(["-CouliFeedbackOfflineOnce"])
        openFeedback(app)
        let submit = element(app, "feedback.submit")
        XCTAssertFalse(submit.isEnabled)
        let price = element(app, "feedback.reason.price")
        let rebate = element(app, "feedback.reason.rebate")
        price.tap()
        XCTAssertTrue(price.isSelected)
        rebate.tap()
        XCTAssertFalse(price.isSelected)
        XCTAssertTrue(rebate.isSelected)
        let note = element(app, "feedback.note")
        note.tap()
        note.typeText("App price")
        XCTAssertEqual(element(app, "feedback.count").label, "9/100")
        XCTAssertTrue(submit.isEnabled)
        save(app, "feedback-writing")
        submit.tap()
        XCTAssertTrue(element(app, "feedback.error").waitForExistence(timeout: 10))
        XCTAssertTrue(rebate.isSelected)
        XCTAssertEqual(note.value as? String, "App price")
        save(app, "feedback-retry")
        submit.tap()
        XCTAssertTrue(app.staticTexts["已收到，谢谢反馈"].waitForExistence(timeout: 8))
        XCTAssertFalse(submit.exists)
        save(app, "feedback-sent")
    }

    func testFeedbackCloseClearsChoiceAndNote() {
        let app = feedbackPage()
        openFeedback(app)
        save(app, "feedback-form")
        element(app, "feedback.reason.info").tap()
        let note = element(app, "feedback.note")
        note.tap()
        note.typeText("Sample")
        element(app, "feedback.close").tap()
        openFeedback(app)
        XCTAssertFalse(element(app, "feedback.reason.info").isSelected)
        XCTAssertFalse(element(app, "feedback.submit").isEnabled)
        XCTAssertEqual(element(app, "feedback.count").label, "0/100")
        XCTAssertNotEqual(note.value as? String, "Sample")
        element(app, "feedback.reason.other").tap()
        element(app, "feedback.submit").tap()
        XCTAssertTrue(app.staticTexts["已收到，谢谢反馈"].waitForExistence(timeout: 8))
    }

    func testFeedbackRemoteSwitchHidesEntry() {
        let app = feedbackPage(["-CouliFeedbackOff"])
        XCTAssertTrue(element(app, "trend.toggle").exists)
        XCTAssertFalse(element(app, "product.feedback").exists)
    }
}

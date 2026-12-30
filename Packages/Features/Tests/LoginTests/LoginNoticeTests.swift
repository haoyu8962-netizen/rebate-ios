@testable import Login
import XCTest

@MainActor
final class LoginNoticeTests: XCTestCase {
    func testOldDismissAndRepeatedContactsCannotConsumeANewerNotice() throws {
        let env = LoginHarness()
        let config = LoginPageConfig(service: env.service, texts: KeyTexts())
        var opens = 0
        config.onCustomerService = { opens += 1 }
        let model = LoginViewModel(config: config)
        model.dialog = .blockedSending("error.44001")
        let old = try XCTUnwrap(model.loginNotice)
        model.handleNotice(old, contact: false)
        XCTAssertNil(model.dialog)
        model.dialog = .blockedSending("error.44001")
        let current = try XCTUnwrap(model.loginNotice)
        XCTAssertNotEqual(old.id, current.id)
        model.handleNotice(old, contact: true)
        model.handleNotice(old, contact: false)
        XCTAssertEqual(opens, 0)
        XCTAssertEqual(model.loginNotice, current)
        model.handleNotice(current, contact: true)
        model.handleNotice(current, contact: true)
        XCTAssertEqual(opens, 1)
        XCTAssertNil(model.dialog)
    }

    func testNoticeCopyAndEscapeNeverGrantConsentOrContactAfterLeaving() throws {
        let env = LoginHarness()
        let config = LoginPageConfig(service: env.service, texts: KeyTexts())
        config.onCustomerService = { XCTFail("取消、协议确认与过期请求都不能跳转") }
        let model = LoginViewModel(config: config)
        model.dialog = .agreeConfirm
        XCTAssertNil(model.loginNotice)
        model.dialog = .blocked("error.44001")
        XCTAssertEqual(model.loginNotice?.messageKey, LoginKeys.riskBlockedDesc)
        model.dialog = .blockedSending("error.44001")
        XCTAssertEqual(model.loginNotice?.messageKey, LoginKeys.blockedSending)
        model.dialog = .oauthBlocked("error.44001")
        let oauth = try XCTUnwrap(model.loginNotice)
        XCTAssertNil(oauth.messageKey)
        XCTAssertEqual(oauth.contactKey, LoginKeys.appeal)
        model.handleNotice(oauth, contact: false)
        XCTAssertFalse(model.agreed)
        model.dialog = .deletionProcessing
        let deletion = try XCTUnwrap(model.loginNotice)
        XCTAssertEqual(deletion.contactKey, LoginKeys.deletionCS)
        model.disappeared()
        model.handleNotice(deletion, contact: true)
        let reopened = try XCTUnwrap(model.loginNotice)
        XCTAssertNotEqual(reopened.id, deletion.id)
        model.appeared()
        model.handleNotice(deletion, contact: true)
        XCTAssertEqual(reopened, model.loginNotice)
        model.handleNotice(reopened, contact: false)
        XCTAssertNil(model.loginNotice)
        XCTAssertFalse(model.agreed)
    }

    func testBindContactRequiresVisibleCurrentRiskPrompt() throws {
        let harness = OAuthHarness()
        try harness.seedSession()
        let log = BindHooksLog()
        let controller = harness.bindController(log)
        controller.appeared()
        controller.dialog = .merge(ticket: "sample", phone: "138****0000", id: 10)
        controller.appeal(dialogId: 10)
        controller.dismissDialog(dialogId: 10)
        XCTAssertEqual(controller.dialog?.id, 10)
        controller.dialog = .abandon(key: "sample", id: 11)
        controller.appeal(dialogId: 11)
        XCTAssertEqual(controller.dialog?.id, 11)
        controller.dialog = .risk(titleKey: "error.44001", id: 12)
        log.active = false
        controller.appeal(dialogId: 12)
        log.active = true
        log.top = false
        controller.appeal(dialogId: 12)
        log.top = true
        controller.appeal(dialogId: 11)
        XCTAssertEqual(log.contacted, 0)
        controller.appeal(dialogId: 12)
        controller.appeal(dialogId: 12)
        XCTAssertEqual(log.contacted, 1)
        XCTAssertNil(controller.dialog)
        controller.invalidate()
    }
}

import CouliNetwork
@testable import Login
import Session
import XCTest

/// UI-r4。通过页面模型走现有的服务与本地桩，确认号码显示方式的调整没有改变发码目标或代替用户同意。
@MainActor
final class LocalPhoneEntryTests: XCTestCase {
    private let local = "13800138000"

    override func setUp() {
        super.setUp()
        LoginStubProtocol.install { _ in okReply("{\"resend_after_sec\":60,\"expires_in_sec\":300}") }
    }

    func testBindRequiresACompleteNumberAndKeepsCooldownAcrossEquivalentFormats() async throws {
        let harness = OAuthHarness()
        try harness.seedSession()
        harness.phone.record(false, generation: harness.client.sessionGeneration)
        let hooks = BindHooksLog()
        let controller = harness.bindController(hooks)
        defer { withExtendedLifetime((harness, hooks)) {} }
        controller.appeared()
        defer { controller.invalidate() }

        for invalid in ["", "+86 138", "12800138000", "99" + local, "13800138O00"] {
            controller.setPhone(invalid)
            XCTAssertFalse(controller.canSendCode, "不完整或无效的号码不能发码")
            controller.sendCode()
            XCTAssertFalse(controller.sending)
            XCTAssertTrue(LoginStubProtocol.requests(path: Paths.sms).isEmpty)
        }
        controller.setPhone("0086 138-0013-8000")
        XCTAssertTrue(controller.canSendCode)
        controller.sendCode()
        await waitUntil { !controller.sending }
        let requests = LoginStubProtocol.requests(path: Paths.sms)
        XCTAssertEqual(requests.count, 1)
        let body = bodyObject(try XCTUnwrap(requests.first).body)
        XCTAssertEqual(body["phone"] as? String, local)
        XCTAssertEqual(body["purpose"] as? String, "bind")

        controller.clearPhone()
        XCTAssertFalse(controller.canSendCode)
        controller.setPhone("+86" + local)
        XCTAssertFalse(controller.canSendCode)
        XCTAssertGreaterThan(controller.resendRemaining, 0)
        controller.setPhone("13900138000")
        XCTAssertTrue(controller.canSendCode)
        controller.setPhone(local)
        XCTAssertFalse(controller.canSendCode)
    }

    func testUnselectedAgreementCanDeclineThenConfirmExactlyOneSms() async throws {
        let harness = LoginHarness()
        let model = LoginViewModel(config: LoginPageConfig(service: harness.service, texts: KeyTexts()))
        model.setPhone("+86 138-0013-8000")
        let original = model.phoneText
        model.requestCode()
        XCTAssertEqual(model.dialog, .agreeConfirm)
        XCTAssertFalse(model.sending)
        model.cancelAgreement()
        XCTAssertNil(model.dialog)
        XCTAssertFalse(model.agreed)
        XCTAssertEqual(model.phoneText, original)
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.sms).isEmpty)

        model.requestCode()
        XCTAssertEqual(model.dialog, .agreeConfirm)
        model.confirmAgreement()
        model.confirmAgreement()
        await waitUntil { model.step == .code }
        XCTAssertTrue(model.agreed)
        XCTAssertNil(model.dialog)
        let requests = LoginStubProtocol.requests(path: Paths.sms)
        XCTAssertEqual(requests.count, 1)
        let body = bodyObject(try XCTUnwrap(requests.first).body)
        XCTAssertEqual(body["phone"] as? String, local)
        XCTAssertEqual(body["purpose"] as? String, "login")

        model.backToPhone()
        model.setPhone("0086" + local)
        model.requestCode()
        XCTAssertEqual(model.step, .code)
        XCTAssertGreaterThan(model.resendCountdown, 0)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 1)
    }
}

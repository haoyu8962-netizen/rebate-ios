@testable import Login
import XCTest

@MainActor
final class LoginFailureRecoveryTests: XCTestCase {
    private let phone = "13800005678"

    private func start(_ env: LoginHarness) -> LoginViewModel {
        let model = LoginViewModel(config: LoginPageConfig(service: env.service, texts: KeyTexts()))
        model.setPhone(phone)
        model.toggleAgreement()
        model.requestCode()
        return model
    }

    func testFailedResendCannotProlongOriginalCodeOrClearItEarly() async {
        for failure in [failReply(50001), .disconnect] {
            let reply = MutableBox(okReply("{\"resend_after_sec\":60,\"expires_in_sec\":300}"))
            LoginStubProtocol.install { _ in reply.value }
            let env = LoginHarness()
            let model = start(env)
            await waitUntil { model.step == .code }
            model.editCode("123")
            env.advance(seconds: 290)
            reply.value = failure
            model.requestCode()
            await waitUntil { !model.sending }
            XCTAssertEqual(model.codeText, "123")
            XCTAssertFalse(model.codeUnavailable)
            env.advance(seconds: 11)
            model.appeared()
            XCTAssertTrue(model.codeUnavailable, "重发结果不确定不能延长原码有效期")
            XCTAssertTrue(model.codeText.isEmpty)
            model.disappeared()
        }
    }

    /// BR-ID-05 规定 50401 的新码有效，与请求断连、明确发送失败不同。
    func testProviderTimeoutReplacesOriginalWithoutPromisingDelivery() async {
        let reply = MutableBox(okReply("{\"resend_after_sec\":60,\"expires_in_sec\":300}"))
        LoginStubProtocol.install { _ in reply.value }
        let env = LoginHarness()
        let model = start(env)
        await waitUntil { model.step == .code }
        model.editCode("123")
        env.advance(seconds: 290)
        reply.value = failReply(50401)
        model.requestCode()
        await waitUntil { !model.sending }
        XCTAssertEqual(model.deliveryText, "login.code.delivery_unknown")
        XCTAssertTrue(model.codeText.isEmpty)
        XCTAssertEqual(model.resendCountdown, 0)
        env.advance(seconds: 11)
        model.appeared()
        XCTAssertFalse(model.codeUnavailable)
        env.advance(seconds: 290)
        model.appeared()
        XCTAssertTrue(model.codeUnavailable)
        model.disappeared()
    }

    func testLoginTimeoutClearsAllDigitsAndWaitsForFreshInput() async {
        LoginStubProtocol.install { request in
            request.path == Paths.sms ? okReply("{\"resend_after_sec\":60}") : .disconnect
        }
        let env = LoginHarness()
        let model = start(env)
        await waitUntil { model.step == .code }
        model.editCode("123456")
        await waitUntil { !model.submitting }
        XCTAssertTrue(model.codeText.isEmpty)
        XCTAssertFalse(model.codeError.isEmpty)
        XCTAssertEqual(model.step, .code)
        XCTAssertFalse(model.codeUnavailable)
        XCTAssertTrue(model.agreed)
        model.appeared()
        model.submit()
        XCTAssertFalse(model.submitting)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.login).count, 1)
        model.disappeared()
    }
}

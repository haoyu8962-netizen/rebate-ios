import Foundation
@testable import Login
import Router
import XCTest

/// 所有请求由 LoginStubProtocol 截获，仅使用静态样例。检查按钮同步点击与异步发送之间的页面归属。
@MainActor
final class SMSPageOwnershipTests: XCTestCase {
    private let phone = "13800138000"

    private func page(_ env: OAuthHarness) -> LoginViewModel {
        LoginStubProtocol.install { request in
            if request.path == Paths.sms {
                return okReply(#"{"resend_after_sec":60,"expires_in_sec":300}"#)
            }
            return failReply(50305)
        }
        env.guestOpens("OrderList")
        let config = LoginPageConfig(service: env.service, texts: KeyTexts())
        config.oauth = env.oauth
        let model = LoginViewModel(config: config)
        model.appeared()
        model.setPhone(phone)
        model.toggleAgreement()
        return model
    }

    func testPopBeforeScheduledSend() async {
        let env = OAuthHarness()
        let model = page(env)
        model.requestCode()
        XCTAssertTrue(model.sending)
        env.router.removeRoute(RoutePolicy.login)
        await waitUntil { !model.sending }
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.sms).isEmpty)
        XCTAssertFalse(env.service.hasReceivedCode(phone))
        XCTAssertEqual(model.step, .phone)
        model.disappeared()
    }

    func testUncheckBeforeScheduledSendAndRetry() async {
        let env = OAuthHarness()
        let model = page(env)
        model.requestCode()
        XCTAssertTrue(model.sending)
        model.toggleAgreement()
        await waitUntil { !model.sending }
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.sms).isEmpty)
        XCTAssertFalse(env.service.hasReceivedCode(phone))
        XCTAssertEqual(model.step, .phone)
        guard model.step == .phone else { return }
        model.requestCode()
        XCTAssertEqual(model.dialog, .agreeConfirm)
        model.confirmAgreement()
        await waitUntil { model.step == .code }
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 1)
        model.disappeared()
    }

    func testDismissDuringAutomaticSubmit() async {
        let env = OAuthHarness()
        let model = page(env)
        model.requestCode()
        await waitUntil { model.step == .code }
        model.setCode("123456")
        XCTAssertTrue(model.submitting)
        env.router.removeRoute(RoutePolicy.login)
        await waitUntil { !model.submitting }
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.login).isEmpty)
        XCTAssertNil(env.tokens.scope)
        XCTAssertNil(model.toast)
        model.disappeared()
    }

    func testAccountSwitchAfterConfirmationCannotReuseDialog() async {
        let env = OAuthHarness()
        let model = page(env)
        model.toggleAgreement()
        model.requestCode()
        XCTAssertEqual(model.dialog, .agreeConfirm)
        env.router.removeRoute(RoutePolicy.login)
        model.confirmAgreement()
        await waitUntil { !model.sending }
        XCTAssertFalse(model.agreed)
        XCTAssertNil(model.dialog)
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.sms).isEmpty)
        model.disappeared()
    }

    func testConfirmedOTPEntryCannotBeOpenedDuringThirdPartyLogin() async {
        let env = OAuthHarness()
        let model = page(env)
        model.requestCode()
        await waitUntil { model.step == .code }
        model.backToPhone()
        LoginStubProtocol.install { _ in okReply(attemptData) }
        model.startOAuth(OAuthProvider.apple)
        await env.waitAuthorizing(env.apple)
        model.continueCode()
        XCTAssertEqual(model.step, .phone)
        env.apple.complete(.cancelled)
        await waitUntil { model.oauthProvider == nil }
        model.continueCode()
        XCTAssertEqual(model.step, .code)
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.sms).isEmpty)
        model.disappeared()
    }

    func testCancelledWrittenRequestCanBeContinuedOnlyAfterFreshAgreement() async {
        let env = OAuthHarness()
        let model = page(env)
        LoginStubProtocol.install { request in
            request.path == Paths.sms ? .hold("sent") : failReply(50305)
        }
        model.requestCode()
        await waitUntil { LoginStubProtocol.isHeld("sent") }
        model.toggleAgreement()
        await waitUntil { LoginStubProtocol.wasStopped("sent") && !env.service.busy }
        XCTAssertFalse(model.agreed)
        XCTAssertEqual(model.step, .phone)
        XCTAssertTrue(model.canContinueCode)
        model.continueCode()
        XCTAssertEqual(model.step, .phone)
        XCTAssertEqual(model.dialog, .agreeConfirm)
        model.confirmAgreement()
        XCTAssertEqual(model.step, .code)
        XCTAssertTrue(model.agreed)
        XCTAssertEqual(model.resendCountdown, 0)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 1)
        model.disappeared()
    }

    func testOldPagePhoneEditsAndNavigationCannotStopFreshSend() async {
        let env = OAuthHarness()
        let old = page(env)
        env.router.removeRoute(RoutePolicy.login)
        let current = page(env)
        LoginStubProtocol.install { request in
            request.path == Paths.sms ? .hold("fresh") : failReply(50305)
        }
        current.requestCode()
        await waitUntil { LoginStubProtocol.isHeld("fresh") }
        let owner = env.service.attemptOwner
        old.clearPhone()
        old.backToPhone()
        old.requestCode()
        XCTAssertTrue(owner.isValid)
        XCTAssertEqual(old.phoneText, phone)
        XCTAssertTrue(current.sending)
        // 完成后 URLSession 也会调用 stopLoading。取消状态必须在交付响应前检查。
        XCTAssertTrue(LoginStubProtocol.isHeld("fresh"))
        XCTAssertFalse(LoginStubProtocol.wasStopped("fresh"))
        LoginStubProtocol.release("fresh", with: okReply(#"{"resend_after_sec":60,"expires_in_sec":300}"#))
        await waitUntil { !current.sending }
        XCTAssertTrue(owner.isValid)
        XCTAssertEqual(current.resendCountdown, 60)
        XCTAssertEqual(current.step, .code)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 1)
        current.disappeared()
        old.disappeared()
    }
}

import CouliNetwork
@testable import Login
import Router
import XCTest

@MainActor
final class SmsLoginCodeLifecycleTests: XCTestCase {
    private let phone = "13800138000"

    private func openLogin(_ app: LoginHarness) -> LoginViewModel {
        app.guestOpensOrders()
        XCTAssertEqual(app.routes.last, "Login")
        let model = LoginViewModel(config: LoginPageConfig(service: app.service, texts: KeyTexts()))
        model.setPhone(phone)
        model.toggleAgreement()
        return model
    }

    private func requestFirstCode(_ app: LoginHarness) async -> LoginViewModel {
        LoginStubProtocol.install { request in
            switch request.path {
            case Paths.sms: okReply(#"{"resend_after_sec":60,"expires_in_sec":300}"#)
            case Paths.login: okReply(loginData(scope: "full"))
            case Paths.logout: okReply()
            default: failReply(50001)
            }
        }
        let model = openLogin(app)
        model.requestCode()
        await waitUntil { model.step == .code && !model.sending }
        XCTAssertEqual(model.resendCountdown, 60)
        XCTAssertTrue(app.service.hasReceivedCode(phone))
        return model
    }

    func testConsumedCodeCannotResumeAfterLogoutButResendDeadlineSurvives() async {
        let app = LoginHarness()
        let first = await requestFirstCode(app)
        first.editCode("123456")
        await waitUntil { !first.submitting && app.client.isolatedSessionScope == "full" }
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.login).count, 1)
        XCTAssertFalse(app.routes.contains("Login"))
        first.disappeared()
        let loggedOut = await app.service.logout()
        XCTAssertTrue(loggedOut)
        XCTAssertNil(app.client.isolatedSessionScope)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.logout).count, 1)

        app.advance(seconds: 17)
        let reopened = openLogin(app)
        defer { reopened.disappeared() }
        XCTAssertEqual(reopened.resendCountdown, 43, "退出后沿用这次发码的原截止时间")
        XCTAssertFalse(app.service.hasReceivedCode(phone), "登录成功后该码已经消费")
        XCTAssertFalse(reopened.canContinueCode)
        XCTAssertFalse(reopened.canRequestCode)
        reopened.continueCode()
        XCTAssertEqual(reopened.step, .phone, "不能继续输入已消费的码")
        reopened.requestCode()
        XCTAssertFalse(reopened.sending)
        XCTAssertEqual(reopened.step, .phone, "冷却中点获取也不能回到旧码页")
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 1)

        app.advance(seconds: 43)
        reopened.appeared()
        XCTAssertEqual(reopened.resendCountdown, 0)
        XCTAssertTrue(reopened.canRequestCode)
        reopened.requestCode()
        await waitUntil { !reopened.sending && reopened.step == .code }
        XCTAssertTrue(reopened.codeText.isEmpty)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 2)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.login).count, 1)
    }

    func testBackBeforeSixthDigitTaskStartsReleasesSubmittingAndAllowsRetry() async {
        let app = LoginHarness()
        let model = await requestFirstCode(app)
        defer { model.disappeared() }
        model.editCode("12345")
        // 同一轮主线程事件内返回，不能在第六位和返回之间让出执行权。
        model.editCode("123456")
        model.backToPhone()
        XCTAssertEqual(model.step, .phone)
        XCTAssertTrue(model.codeText.isEmpty)
        for _ in 0..<10 {
            await Task.yield()
        }
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.login).isEmpty)
        XCTAssertNil(app.client.isolatedSessionScope)
        XCTAssertFalse(app.service.busy)
        XCTAssertFalse(model.submitting, "尚未启动的登录任务退出后不能锁死手机号页")
        XCTAssertTrue(model.canContinueCode, "登录未发出，验证码仍然可用")
        XCTAssertTrue(model.canRequestCode)
        model.continueCode()
        guard model.step == .code else { return XCTFail("用户应能回到验证码页") }
        XCTAssertTrue(model.codeText.isEmpty)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 1)
        model.editCode("654321")
        await waitUntil { !model.submitting && app.client.isolatedSessionScope == "full" }
        let requests = LoginStubProtocol.requests(path: Paths.login)
        XCTAssertEqual(requests.map { bodyObject($0.body)["code"] as? String }, ["654321"])
    }
}

import CouliNetwork
@testable import Login
import XCTest

/// BR-ID-05 细则「供应商拒绝时的返回」：50401 时新码照常生效、同 purpose 的旧码作废；50001 时新码不生效、旧码保留。
/// 客户端断连无法判断服务端是否收到，不能替用户抹掉已经输入的码。真实 ApiClient 与绑手机执行器，只换传输层。
@MainActor
final class BindPhoneSmsUncertainTests: XCTestCase {
    private let phone = "13800138000"
    private let sentOK = okReply(#"{"resend_after_sec":60,"expires_in_sec":300}"#)

    /// `sms`、`binds` 按次序回答，用完后重复最后一个。
    private func open(sms: [LoginStubProtocol.Reply], binds: [LoginStubProtocol.Reply] = []) throws -> BindFixture {
        let smsQueue = MutableBox(sms)
        let bindQueue = MutableBox(binds)
        LoginStubProtocol.install { request in
            switch request.path {
            case Paths.sms: Self.next(smsQueue)
            case Paths.bindPhone: Self.next(bindQueue)
            case Paths.me: okReply(meData(phoneBound: false))
            default: okReply()
            }
        }
        let app = OAuthHarness()
        try app.seedSession()
        app.phone.record(false, generation: app.client.sessionGeneration)
        let log = BindHooksLog()
        let controller = app.bindController(log)
        controller.appeared()
        controller.setPhone(phone)
        return BindFixture(harness: app, log: log, controller: controller)
    }

    private nonisolated static func next(_ queue: MutableBox<[LoginStubProtocol.Reply]>) -> LoginStubProtocol.Reply {
        guard let first = queue.value.first else { return okReply() }
        if queue.value.count > 1 {
            queue.value.removeFirst()
        }
        return first
    }

    private func send(_ controller: BindPhoneController) async {
        controller.sendCode()
        XCTAssertTrue(controller.sending, "前提：发码已经发起")
        await waitUntil { !controller.sending }
    }

    /// 首次发码成功、已输入五位，并走完重发冷却。
    private func typedFiveDigits(_ fixture: BindFixture) async {
        let controller = fixture.controller
        await send(controller)
        XCTAssertTrue(controller.showingCode, "前提：首次发码成功后进入验证码步")
        controller.editEnteredCode("12345", form: controller.formGenValue)
        XCTAssertEqual(controller.code, "12345")
        fixture.harness.advance(seconds: 61)
        controller.tick()
        XCTAssertTrue(controller.canSendCode)
    }

    private var submittedCodes: [String?] {
        LoginStubProtocol.requests(path: Paths.bindPhone).map { bodyObject($0.body)["code"] as? String }
    }

    func testFirstProviderTimeoutOpensCodeEntryAndAcceptsDeliveredCode() async throws {
        let fixture = try open(sms: [failReply(50401)])
        let controller = fixture.controller
        defer { controller.invalidate() }
        await send(controller)
        XCTAssertTrue(controller.showingCode, "短信可能已送达，应能直接输入收到的码")
        XCTAssertTrue(controller.code.isEmpty)
        XCTAssertFalse(controller.codeExpired)
        XCTAssertEqual(controller.resendRemaining, 0, "供应商超时不计入成功发送，不起重发倒计时")
        XCTAssertTrue(controller.canSendCode)
        XCTAssertFalse(fixture.log.announced.contains("login.code.sent_to|phone=138****8000"), "未确认送达，不播报已发送")
        guard controller.showingCode else { return }
        controller.editEnteredCode("123456", form: controller.formGenValue)
        await waitUntil { fixture.log.completed.count == 1 }
        XCTAssertEqual(submittedCodes, ["123456"])
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 1)
    }

    func testResendProviderTimeoutDiscardsPreviousDigits() async throws {
        let fixture = try open(sms: [sentOK, failReply(50401)])
        let controller = fixture.controller
        defer { controller.invalidate() }
        await typedFiveDigits(fixture)
        await send(controller)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 2)
        XCTAssertTrue(controller.showingCode)
        XCTAssertTrue(controller.code.isEmpty, "50401 后旧码已作废，不能与新码拼接")
        controller.editEnteredCode(controller.code + "6", form: controller.formGenValue)
        XCTAssertEqual(controller.code, "6")
        XCTAssertFalse(controller.submitting)
        XCTAssertTrue(submittedCodes.isEmpty, "只输入新码第一位时不能提交")
        controller.editEnteredCode("678901", form: controller.formGenValue)
        await waitUntil { fixture.log.completed.count == 1 }
        XCTAssertEqual(submittedCodes, ["678901"])
    }

    func testProviderTimeoutAfterExpiredCodeReopensEntry() async throws {
        let fixture = try open(sms: [sentOK, failReply(50401)], binds: [failReply(20003), okReply()])
        let controller = fixture.controller
        defer { controller.invalidate() }
        await send(controller)
        controller.editEnteredCode("123456", form: controller.formGenValue)
        await waitUntil { controller.codeExpired }
        fixture.harness.advance(seconds: 61)
        controller.tick()
        await send(controller)
        XCTAssertFalse(controller.codeExpired, "超时的新码照常生效，输入框应恢复")
        XCTAssertNil(controller.codeError, "上一个码的失效提示不能留在新码上")
        controller.editEnteredCode("654321", form: controller.formGenValue)
        await waitUntil { !controller.submitting }
        XCTAssertEqual(submittedCodes, ["123456", "654321"])
    }

    func testDisconnectedResendKeepsPreviousDigits() async throws {
        try await checkKeepsDigits(after: .disconnect)
    }

    func testFailedResendKeepsPreviousDigits() async throws {
        try await checkKeepsDigits(after: failReply(50001))
    }

    func testFirstSendFailureDoesNotOpenCodeEntry() async throws {
        let fixture = try open(sms: [failReply(50001)])
        let controller = fixture.controller
        defer { controller.invalidate() }
        await send(controller)
        XCTAssertFalse(controller.showingCode, "发送失败的码不生效")
        XCTAssertFalse(controller.canContinueCode)
        XCTAssertNotNil(controller.notice)
        XCTAssertTrue(controller.canSendCode)
    }

    private func checkKeepsDigits(after reply: LoginStubProtocol.Reply) async throws {
        let fixture = try open(sms: [sentOK, reply])
        let controller = fixture.controller
        defer { controller.invalidate() }
        await typedFiveDigits(fixture)
        await send(controller)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 2)
        XCTAssertTrue(controller.showingCode)
        XCTAssertEqual(controller.code, "12345", "旧码仍可能有效，不能抹掉")
        XCTAssertFalse(controller.codeExpired)
        XCTAssertNotNil(controller.notice, "失败须有反馈")
        XCTAssertTrue(submittedCodes.isEmpty)
        controller.editEnteredCode("123456", form: controller.formGenValue)
        await waitUntil { fixture.log.completed.count == 1 }
        XCTAssertEqual(submittedCodes, ["123456"])
    }
}

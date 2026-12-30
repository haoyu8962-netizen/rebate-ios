import CouliNetwork
@testable import Login
import XCTest

/// BR-ID-05：码五分钟内有效，与重发冷却无关。离页重进或冷却结束都能继续输入已收到的码；
/// 过期、换账号、并号核销（BR-ID-06）之后不能继续。各页面共用同一个会话级 BindPhoneService。
@MainActor
final class BindPhoneCodeResumeTests: XCTestCase {
    private let phone = "13800138000"
    private let mergeable = failReply(30411, data: #"{"reason":"mergeable","merge_ticket":"ticket-demo"}"#)

    private func harness(sms: LoginStubProtocol.Reply? = nil, bind: LoginStubProtocol.Reply = okReply()) throws
        -> OAuthHarness {
        let sent = sms ?? okReply(#"{"resend_after_sec":60,"expires_in_sec":300}"#)
        LoginStubProtocol.install { request in
            switch request.path {
            case Paths.sms: sent
            case Paths.bindPhone: bind
            case Paths.me: okReply(meData(phoneBound: false))
            default: okReply()
            }
        }
        let app = OAuthHarness()
        try app.seedSession()
        app.phone.record(false, generation: app.client.sessionGeneration)
        return app
    }

    private func page(_ app: OAuthHarness) -> BindFixture {
        let log = BindHooksLog()
        let controller = app.bindController(log)
        controller.appeared()
        controller.setPhone(phone)
        return BindFixture(harness: app, log: log, controller: controller)
    }

    private func requestCode(_ controller: BindPhoneController) async {
        controller.sendCode()
        await waitUntil { !controller.sending }
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 1)
    }

    private func checkCannotContinue(_ controller: BindPhoneController, _ reason: String,
                                     file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(controller.canContinueCode, reason, file: file, line: line)
        controller.continueCode()
        XCTAssertFalse(controller.showingCode, reason, file: file, line: line)
    }

    private func checkContinues(_ fixture: BindFixture, file: StaticString = #filePath, line: UInt = #line) async {
        let controller = fixture.controller
        XCTAssertFalse(controller.showingCode, "前提：停在手机号步", file: file, line: line)
        XCTAssertTrue(controller.canContinueCode, "有效期内应能继续输入", file: file, line: line)
        controller.continueCode()
        XCTAssertTrue(controller.showingCode, file: file, line: line)
        XCTAssertTrue(controller.code.isEmpty, file: file, line: line)
        guard controller.showingCode else { return }
        controller.editEnteredCode("123456", form: controller.formGenValue)
        await waitUntil({ fixture.log.completed.count == 1 }, file: file, line: line)
        let writes = LoginStubProtocol.requests(path: Paths.bindPhone)
        XCTAssertEqual(writes.map { bodyObject($0.body)["code"] as? String }, ["123456"], file: file, line: line)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 1, "继续输入不重新发码", file: file, line: line)
    }

    // MARK: - 可以继续

    func testNewPageContinuesDuringCooldownOnlyForSentNumber() async throws {
        let app = try harness()
        let first = page(app)
        await requestCode(first.controller)
        first.controller.invalidate()
        app.advance(seconds: 10)
        let next = page(app)
        defer { next.controller.invalidate() }
        XCTAssertEqual(next.controller.resendRemaining, 50, "沿用原发码的冷却")
        next.controller.setPhone("13900139000")
        checkCannotContinue(next.controller, "另一个号码没有发过码")
        next.controller.setPhone(phone)
        await checkContinues(next)
    }

    func testSamePageContinuesAfterCooldown() async throws {
        let app = try harness()
        let current = page(app)
        defer { current.controller.invalidate() }
        await requestCode(current.controller)
        current.controller.editPhone()
        app.advance(seconds: 61)
        current.controller.tick()
        XCTAssertEqual(current.controller.resendRemaining, 0)
        XCTAssertTrue(current.controller.canSendCode, "同时允许重新获取")
        await checkContinues(current)
    }

    func testNewPageContinuesUntilLastSecondOfValidity() async throws {
        let app = try harness()
        let first = page(app)
        await requestCode(first.controller)
        first.controller.invalidate()
        app.advance(seconds: 299)
        let next = page(app)
        defer { next.controller.invalidate() }
        await checkContinues(next)
    }

    func testNewPageContinuesCodeFromProviderTimeout() async throws {
        let app = try harness(sms: failReply(50401))
        let first = page(app)
        await requestCode(first.controller)
        first.controller.invalidate()
        let next = page(app)
        defer { next.controller.invalidate() }
        XCTAssertEqual(next.controller.resendRemaining, 0)
        await checkContinues(next)
    }

    // MARK: - 不可继续

    func testExpiredCodeCannotContinueOnSameOrNewPage() async throws {
        let app = try harness()
        let first = page(app)
        await requestCode(first.controller)
        first.controller.editPhone()
        app.advance(seconds: 300)
        first.controller.tick()
        checkCannotContinue(first.controller, "满五分钟即过期")
        XCTAssertTrue(first.controller.canSendCode)
        first.controller.invalidate()
        let next = page(app)
        defer { next.controller.invalidate() }
        checkCannotContinue(next.controller, "新页面不能恢复过期的码")
        XCTAssertTrue(next.controller.canSendCode)
    }

    func testFailedResendDoesNotExtendPreviousValidity() async throws {
        let app = try harness()
        let first = page(app)
        await requestCode(first.controller)
        app.advance(seconds: 100)
        LoginStubProtocol.install { $0.path == Paths.sms ? failReply(50001) : okReply() }
        first.controller.tick()
        await requestCode(first.controller)
        first.controller.invalidate()
        app.advance(seconds: 199)
        let valid = page(app)
        XCTAssertTrue(valid.controller.canContinueCode, "50001 不作废原码")
        valid.controller.invalidate()
        app.advance(seconds: 1)
        let expired = page(app)
        defer { expired.controller.invalidate() }
        checkCannotContinue(expired.controller, "50001 没有生成有效新码，不能延长原码")
    }

    func testServerInvalidatedCodeCannotContinueOnNewPage() async throws {
        let app = try harness(bind: failReply(20003))
        let first = page(app)
        await requestCode(first.controller)
        first.controller.editEnteredCode("123456", form: first.controller.formGenValue)
        await waitUntil { first.controller.codeExpired }
        first.controller.invalidate()
        let next = page(app)
        defer { next.controller.invalidate() }
        XCTAssertEqual(next.controller.resendRemaining, 60, "失效不能缩短重发冷却")
        checkCannotContinue(next.controller, "服务端已判定失效")
    }

    func testAnotherAccountCannotContinue() async throws {
        let app = try harness()
        let first = page(app)
        await requestCode(first.controller)
        first.controller.editPhone()
        try app.seedSession(account: "u2")
        app.phone.record(false, generation: app.client.sessionGeneration)
        app.bind.ownershipChanged()
        first.controller.continueCode()
        XCTAssertFalse(first.controller.showingCode, "旧账号的页面不能继续")
        first.controller.invalidate()
        let next = page(app)
        defer { next.controller.invalidate() }
        checkCannotContinue(next.controller, "不能沿用上一账号的发码记录")
    }

    func testMergeConsumedCodeCannotContinueOnSameOrNewPage() async throws {
        let app = try harness(bind: mergeable)
        let first = page(app)
        await requestCode(first.controller)
        first.controller.editEnteredCode("123456", form: first.controller.formGenValue)
        await waitUntil { first.controller.dialog != nil }
        first.controller.cancelMerge(dialogId: try XCTUnwrap(first.controller.dialog?.id))
        first.controller.editPhone()
        checkCannotContinue(first.controller, "30411 mergeable 已核销该码")
        first.controller.invalidate()
        app.advance(seconds: 61)
        let next = page(app)
        defer { next.controller.invalidate() }
        checkCannotContinue(next.controller, "新页面不能恢复已核销的码")
        XCTAssertTrue(next.controller.canSendCode)
    }

    /// 核销是服务端事实，原页面离开后才收到结果也要记下。
    func testMergeConsumptionArrivingAfterLeaveBlocksNewPage() async throws {
        let app = try harness(bind: .hold("bind"))
        let first = page(app)
        await requestCode(first.controller)
        first.controller.editEnteredCode("123456", form: first.controller.formGenValue)
        await waitUntil { LoginStubProtocol.isHeld("bind") }
        first.controller.invalidate()
        LoginStubProtocol.release("bind", with: mergeable)
        await waitUntil { !app.bind.writing(first.controller.owner) }
        let next = page(app)
        defer { next.controller.invalidate() }
        checkCannotContinue(next.controller, "离页后到达的核销结果仍然有效")
    }
}

import CouliNetwork
@testable import Login
import XCTest

/// 真实发码进入验证码步后，码被服务端核销或判定失效（BR-ID-05、BR-ID-06）。无论结果到达时页面是否可见，
/// 回到输入框都不能留着已用的码，也不能只剩一个没有说明的死输入框。
@MainActor
final class BindPhoneSpentCodeTests: XCTestCase {
    private let mergeable = failReply(30411, data: #"{"reason":"mergeable","merge_ticket":"ticket-demo"}"#)

    // MARK: - 30411 没有票据

    func testTakenNumberWithoutTicketExplainsSpentCode() async throws {
        let fixture = try await openCode(bind: failReply(30411))
        defer { fixture.controller.invalidate() }
        enter("123456", fixture)
        await waitUntil { self.writes.count == 1 && !fixture.controller.submitting }
        XCTAssertNil(fixture.controller.dialog, "没有票据不能提供并号")
        XCTAssertNotNil(fixture.controller.notice, "仍须说明号码已注册")
        await checkSpent(fixture)
        await checkRecovers(fixture)
    }

    // MARK: - 20003

    func testExpiredResultWhileHiddenIsExplainedOnReturn() async throws {
        let fixture = try await hiddenResult(failReply(20003))
        defer { fixture.controller.invalidate() }
        show(fixture)
        XCTAssertEqual(fixture.controller.codeError, "error.20003")
        await checkSpent(fixture)
        await checkRecovers(fixture)
    }

    // MARK: - 并号

    func testMergeDialogDroppedInBackgroundExplainsSpentCode() async throws {
        let fixture = try await openCode(bind: mergeable)
        let controller = fixture.controller
        defer { controller.invalidate() }
        enter("123456", fixture)
        await waitUntil { controller.dialog != nil }
        hide(fixture)
        XCTAssertNil(controller.dialog)
        show(fixture)
        XCTAssertNil(controller.dialog, "旧弹窗不补弹")
        await checkSpent(fixture)
        await checkRecovers(fixture)
    }

    func testMergeResultWhileHiddenExplainsSpentCode() async throws {
        let fixture = try await hiddenResult(mergeable)
        defer { fixture.controller.invalidate() }
        show(fixture)
        XCTAssertNil(fixture.controller.dialog, "隐藏期间到达的弹窗不补弹")
        await checkSpent(fixture)
        await checkRecovers(fixture)
    }
}

private extension BindPhoneSpentCodeTests {
    var writes: [LoginStubProtocol.Recorded] {
        LoginStubProtocol.requests(path: Paths.bindPhone)
    }

    /// 首次绑定得到 `bind`，之后成功。
    func openCode(bind: LoginStubProtocol.Reply) async throws -> BindFixture {
        let first = MutableBox<LoginStubProtocol.Reply?>(bind)
        LoginStubProtocol.install { request in
            switch request.path {
            case Paths.sms:
                return okReply(#"{"resend_after_sec":60,"expires_in_sec":300}"#)
            case Paths.me:
                return okReply(meData(phoneBound: false))
            case Paths.bindPhone:
                defer { first.value = nil }
                return first.value ?? okReply()
            default:
                return okReply()
            }
        }
        let app = OAuthHarness()
        try app.seedSession()
        app.phone.record(false, generation: app.client.sessionGeneration)
        let log = BindHooksLog()
        let controller = app.bindController(log)
        controller.appeared()
        controller.setPhone("13800138000")
        controller.sendCode()
        await waitUntil { controller.showingCode && !controller.sending }
        return BindFixture(harness: app, log: log, controller: controller)
    }

    func enter(_ code: String, _ fixture: BindFixture) {
        fixture.controller.editEnteredCode(code, form: fixture.controller.formGenValue)
    }

    func hide(_ fixture: BindFixture) {
        fixture.log.active = false
        fixture.controller.disappeared()
    }

    func show(_ fixture: BindFixture) {
        fixture.log.active = true
        fixture.controller.appeared()
    }

    /// 提交后切走，结果在隐藏期间落定。
    func hiddenResult(_ reply: LoginStubProtocol.Reply) async throws -> BindFixture {
        let fixture = try await openCode(bind: .hold("bind"))
        enter("123456", fixture)
        await waitUntil { LoginStubProtocol.isHeld("bind") }
        hide(fixture)
        LoginStubProtocol.release("bind", with: reply)
        await waitUntil { !fixture.controller.submitting }
        return fixture
    }

    func checkSpent(_ fixture: BindFixture, file: StaticString = #filePath, line: UInt = #line) async {
        let controller = fixture.controller
        XCTAssertTrue(controller.showingCode, "停在验证码步", file: file, line: line)
        XCTAssertTrue(controller.code.isEmpty, "已用的码要清掉", file: file, line: line)
        XCTAssertTrue(controller.codeExpired, "输入框不能再接受这一轮的码", file: file, line: line)
        XCTAssertFalse(controller.canSubmit, file: file, line: line)
        XCTAssertFalse(controller.canContinueCode, file: file, line: line)
        XCTAssertTrue(["bind_phone.code.used", "error.20003"].contains(controller.codeError ?? ""),
                      "输入框旁要说明需重新获取，实际：\(controller.codeError ?? "无")", file: file, line: line)
        enter("999999", fixture)
        controller.submitEnteredCode()
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(writes.count, 1, "不能再次提交", file: file, line: line)
    }

    /// 重新获取后恢复正常输入，旧提示不留在新码上。
    func checkRecovers(_ fixture: BindFixture, file: StaticString = #filePath, line: UInt = #line) async {
        let controller = fixture.controller
        fixture.harness.advance(seconds: 61)
        controller.tick()
        XCTAssertTrue(controller.canSendCode, file: file, line: line)
        controller.sendCode()
        await waitUntil({ !controller.sending }, file: file, line: line)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 2, file: file, line: line)
        XCTAssertFalse(controller.codeExpired, file: file, line: line)
        XCTAssertNil(controller.codeError, file: file, line: line)
        enter("654321", fixture)
        await waitUntil({ fixture.log.completed.count == 1 }, file: file, line: line)
        XCTAssertEqual(writes.last.map { bodyObject($0.body)["code"] as? String }, "654321", file: file, line: line)
    }
}

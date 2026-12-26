import CouliNetwork
import Foundation
@testable import Login
import XCTest

/// APP-17 验证两步表单的用户操作。底层提交与未决单走真实服务，只有 HTTP 响应为夹具。
@MainActor
final class BindPhoneStepTests: XCTestCase {
    private let phone = "13800138000"

    private func make(
        sms: LoginStubProtocol.Reply = okReply(#"{"resend_after_sec":60,"expires_in_sec":300}"#),
        binding: LoginStubProtocol.Reply = okReply()
    ) throws -> BindFixture {
        LoginStubProtocol.install { request in
            switch request.path {
            case Paths.sms: sms
            case Paths.bindPhone: binding
            default: okReply()
            }
        }
        let harness = OAuthHarness()
        try harness.seedSession()
        harness.phone.record(false, generation: harness.client.sessionGeneration)
        let log = BindHooksLog()
        let controller = harness.bindController(log)
        controller.appeared()
        return BindFixture(harness: harness, log: log, controller: controller)
    }

    private func send(_ fixture: BindFixture) async {
        let page = fixture.controller
        page.setPhone(phone)
        XCTAssertTrue(page.canAdvance)
        page.advanceFromPhone()
        page.advanceFromPhone()
        await waitUntil { !page.sending }
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 1)
    }

    func testNoPartialSubmissionAndOnePerCompleteEntry() async throws {
        let fixture = try make(binding: .hold("bind"))
        let page = fixture.controller
        page.setPhone("13800")
        XCTAssertFalse(page.canAdvance)
        page.advanceFromPhone()
        page.inputCode("123456")
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.sms).isEmpty)
        await send(fixture)
        XCTAssertTrue(page.enteringCode)
        page.inputCode("12345")
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.bindPhone).isEmpty)
        page.inputCode("123456")
        page.inputCode("123456")
        page.inputCode("543210")
        await waitUntil { LoginStubProtocol.isHeld("bind") }
        XCTAssertEqual(page.code, "123456")
        XCTAssertFalse(page.acceptsDigits)
        LoginStubProtocol.release("bind", with: okReply())
        await waitUntil { fixture.log.completed.count == 1 }
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.bindPhone).count, 1)
    }

    func testReturnReusesSentCodeButChangingNumbersDropsIt() async throws {
        let fixture = try make()
        await send(fixture)
        let page = fixture.controller
        page.inputCode("123")
        page.returnToPhone()
        XCTAssertFalse(page.enteringCode)
        XCTAssertEqual(page.phone, phone)
        XCTAssertEqual(page.code, "")
        XCTAssertTrue(page.canReopenCode)
        XCTAssertEqual(page.resendRemaining, 60)
        page.advanceFromPhone()
        XCTAssertTrue(page.enteringCode)
        page.resend()
        page.inputCode("45")
        page.setPhone("13800138001")
        XCTAssertFalse(page.enteringCode)
        XCTAssertTrue(page.code.isEmpty)
        XCTAssertFalse(page.canReopenCode)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 1)
    }

    func testSmsRateLimitDoesNotCountAsSent() async throws {
        let fixture = try make(sms: failReply(42901, headers: ["Retry-After": "30"]))
        await send(fixture)
        let page = fixture.controller
        XCTAssertFalse(page.enteringCode)
        XCTAssertFalse(page.canReopenCode)
        XCTAssertFalse(page.canAdvance)
        page.advanceFromPhone()
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 1)
        fixture.harness.advance(seconds: 31)
        page.tick()
        XCTAssertTrue(page.canAdvance)
    }

    func testDismissedOrRebuiltOwnerCannotSubmitDigits() async throws {
        let fixture = try make()
        await send(fixture)
        let page = fixture.controller
        page.disappeared()
        page.inputCode("123456")
        XCTAssertTrue(page.code.isEmpty)
        page.appeared()
        try fixture.harness.seedSession(account: "someone-else")
        page.inputCode("123456")
        XCTAssertTrue(page.code.isEmpty)
        page.invalidate()
        XCTAssertFalse(page.enteringCode)
        XCTAssertTrue(page.phone.isEmpty)
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.bindPhone).isEmpty)
    }

    func testOutdatedSmsMayStartCooldownButNeverSwitchesForm() async throws {
        let fixture = try make(sms: .hold("old-sms"))
        let page = fixture.controller
        page.setPhone(phone)
        page.advanceFromPhone()
        await waitUntil { LoginStubProtocol.isHeld("old-sms") }
        page.clearPhone()
        page.setPhone(phone)
        LoginStubProtocol.release("old-sms", with: okReply(#"{"resend_after_sec":66,"expires_in_sec":300}"#))
        await waitUntil { !page.sending }
        XCTAssertFalse(page.enteringCode)
        XCTAssertTrue(page.canReopenCode)
        XCTAssertEqual(page.resendRemaining, 66)
        XCTAssertTrue(fixture.log.announced.isEmpty)
    }

    func testWrongCodeClearsDigitsAndKeepsPhone() async throws {
        let fixture = try make(binding: failReply(20002))
        await send(fixture)
        let page = fixture.controller
        page.inputCode("111111")
        await waitUntil { page.codeError != nil }
        XCTAssertTrue(page.enteringCode)
        XCTAssertEqual(page.code, "")
        XCTAssertEqual(page.phone, phone)
        XCTAssertTrue(page.acceptsDigits)
        page.inputCode("1")
        XCTAssertNil(page.codeError)
    }

    func testOccupiedNumberReturnsToPhoneAndDiscardsDigits() async throws {
        let fixture = try make(binding: failReply(30411))
        await send(fixture)
        let page = fixture.controller
        page.inputCode("123456")
        await waitUntil { page.phoneError != nil }
        XCTAssertEqual(page.phoneError, "error.30411")
        XCTAssertEqual(page.code, "")
        XCTAssertFalse(page.enteringCode)
        XCTAssertEqual(page.phone, phone)
        XCTAssertNil(page.dialog)
    }

    func testCancelMergeAllowsFreshCodeOnly() async throws {
        let fixture = try make(binding: failReply(30411, data: #"{"reason":"mergeable","merge_ticket":"one"}"#))
        await send(fixture)
        let page = fixture.controller
        page.inputCode("123456")
        await waitUntil { page.dialog != nil }
        guard case let .merge(_, _, id) = page.dialog else { return XCTFail("没有弹出并号确认") }
        page.cancelMerge(dialogId: id)
        page.confirmMerge(dialogId: id)
        XCTAssertTrue(page.enteringCode)
        XCTAssertTrue(page.code.isEmpty)
        XCTAssertEqual(page.phone, phone)
        XCTAssertTrue(LoginStubProtocol.requests(path: "/v1/auth/merge").isEmpty)
    }
}

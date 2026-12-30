import CouliNetwork
@testable import Login
import XCTest

@MainActor
final class BindPhoneResendInputTests: XCTestCase {
    func testBindPhoneResendDiscardsFiveDigitsBeforeAutoBinding() async throws {
        LoginStubProtocol.install { request in
            request.path == Paths.sms ? okReply(#"{"resend_after_sec":60,"expires_in_sec":300}"#) : okReply()
        }
        let app = OAuthHarness()
        try app.seedSession()
        app.phone.record(false, generation: app.client.sessionGeneration)
        let log = BindHooksLog()
        let controller = app.bindController(log)
        defer {
            controller.invalidate()
            withExtendedLifetime((app, log)) {}
        }
        controller.appeared()
        controller.setPhone("13800138000")
        controller.sendCode()
        await waitUntil { !controller.sending && controller.resendRemaining > 0 }
        controller.editEnteredCode("12345", form: controller.formGenValue)
        XCTAssertEqual(controller.code, "12345")
        XCTAssertFalse(controller.canSendCode)
        app.advance(seconds: 61)
        controller.tick()
        XCTAssertTrue(controller.canSendCode)
        controller.sendCode()
        await waitUntil { !controller.sending && controller.resendRemaining > 0 }
        let sends = LoginStubProtocol.requests(path: Paths.sms)
        XCTAssertEqual(sends.map { bodyObject($0.body)["phone"] as? String }, ["13800138000", "13800138000"])
        XCTAssertTrue(controller.code.isEmpty, "重发成功应清空上一条短信的前五位")

        // 六格输入框传回整段新值，模拟在当前显示内容后只按一个数字键。
        let form = controller.formGenValue
        controller.editEnteredCode(controller.code + "6", form: form)
        XCTAssertEqual(controller.code, "6")
        XCTAssertFalse(controller.submitting)
        await waitUntil { !controller.submitting }
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.bindPhone).isEmpty)
        controller.editEnteredCode("678901", form: form)
        await waitUntil { !controller.submitting }
        let writes = LoginStubProtocol.requests(path: Paths.bindPhone)
        XCTAssertEqual(writes.map { bodyObject($0.body)["code"] as? String }, ["678901"])
        XCTAssertEqual(log.completed.map(\.0), [controller.entryId])
    }
}

@testable import Couli
import Login
import Me
import MeCore
import XCTest

/// 通过真实设置动作、换号控制器和共享发码服务发起请求。本地替身只改变回包的顺序。
@MainActor
final class PhoneChangeInputOwnershipTests: App13a2TestCase {
    private static let other = "13600004411"

    private static var sentCode: WalletStubProtocol.Reply {
        code(0, #"{"resend_after_sec":60,"expires_in_sec":300}"#)
    }

    private func releaseForPreviousNumber(_ reply: WalletStubProtocol.Reply, expectCooldown: Bool) async throws {
        let fixture = fixture()
        let (_, controller) = try await enter(fixture)
        await passStep1(controller)
        script.on(Self.smsSend, .hold)
        act(controller).newPhone(Self.newPhone)
        act(controller).requestNewCode()
        await waitUntil("等待第一个新号的发码请求") { self.heldId(Self.smsSend) != nil }
        let held = try XCTUnwrap(heldId(Self.smsSend))
        XCTAssertEqual(bindSms.last?.json["phone"] as? String, Self.newPhone)
        let owner = fixture.bind.identity()
        XCTAssertTrue(fixture.bind.smsSending(owner, phone: Self.newPhone))
        act(controller).newPhone(Self.other)
        act(controller).newCode("27")
        let previousAnnouncement = controller.state.announce?.id
        WalletStubProtocol.release(held, with: reply)
        await waitUntil("原号码的共享发码服务未结算") {
            !fixture.bind.smsSending(owner, phone: Self.newPhone)
        }
        await settle()
        XCTAssertEqual(controller.state.step, .step2)
        XCTAssertEqual(controller.state.newPhone, Self.other)
        XCTAssertEqual(controller.state.newCode, "27", "迟到的拦截不能清除另一号码正在输入的验证码")
        XCTAssertFalse(controller.state.newSending)
        XCTAssertFalse(controller.state.newCodeSent)
        XCTAssertEqual(controller.state.newResendLeftSec, 0)
        XCTAssertNil(controller.state.phoneError)
        XCTAssertNil(controller.state.codeError)
        XCTAssertNil(controller.state.dialog)
        XCTAssertNil(controller.state.notice)
        XCTAssertEqual(controller.state.announce?.id, previousAnnouncement)
        XCTAssertTrue(controller.newCodeSendEnabled)
        XCTAssertTrue(controller.hasStepToken)
        XCTAssertTrue(binds.isEmpty)
        XCTAssertEqual(bindSms.count, 1)
        if expectCooldown {
            XCTAssertGreaterThan(
                fixture.bind.smsRemainingSec(owner, phone: Self.newPhone, now: fixture.bind.clock()),
                0
            )
            act(controller).newPhone(Self.newPhone)
            XCTAssertGreaterThan(controller.state.newResendLeftSec, 0)
            act(controller).requestNewCode()
            await settle()
            XCTAssertEqual(bindSms.count, 1, "切回原手机号不允许提前重发")
        }
    }

    func testLateSuccessSettlesOnlyThePhoneWhichRequestedTheCode() async throws {
        try await releaseForPreviousNumber(Self.sentCode, expectCooldown: true)
    }

    func testLatePhoneValidationFailureDoesNotMarkTheReplacementNumber() async throws {
        try await releaseForPreviousNumber(
            Self.code(20001, #"{"fields":["phone"],"reason":"phone_invalid"}"#), expectCooldown: false
        )
    }

    func testLateRiskDoesNotInterruptOrClearTheReplacementNumber() async throws {
        try await releaseForPreviousNumber(
            Self.code(44001, #"{"risk_msg_code":"phone_blacklisted"}"#), expectCooldown: false
        )
    }

    func testChangingTargetClearsCodeAndCannotSubmitThePreviousPair() async throws {
        let fixture = fixture()
        let (_, controller) = try await enter(fixture)
        await passStep1(controller)
        script.on(Self.smsSend, Self.sentCode)
        act(controller).newPhone(Self.newPhone)
        act(controller).requestNewCode()
        await waitUntil("新号发码未成功") { controller.state.newCodeSent && !controller.state.newSending }
        act(controller).newCode("654321")
        XCTAssertTrue(controller.submitEnabled, "控制器原有手动提交路径仍然可用")
        act(controller).newPhone(Self.other)
        XCTAssertTrue(controller.state.newCode.isEmpty)
        XCTAssertFalse(controller.state.newCodeSent)
        XCTAssertFalse(controller.submitEnabled)
        act(controller).submit()
        await quietWindow(0.25)
        XCTAssertTrue(binds.isEmpty, "换号前的验证码不能与新号码拼成一次提交")
        XCTAssertTrue(records().isEmpty)
        act(controller).newPhone(Self.newPhone)
        XCTAssertTrue(controller.state.newCode.isEmpty)
        XCTAssertGreaterThan(controller.state.newResendLeftSec, 0)
        XCTAssertFalse(controller.newCodeSendEnabled)
        XCTAssertEqual(bindSms.count, 1)
    }

    func testReturningToTheSameDigitsBeforeDeliveryOnlyRestoresTheSharedCountdown() async throws {
        let fixture = fixture()
        let (_, controller) = try await enter(fixture)
        await passStep1(controller)
        script.on(Self.smsSend, .hold)
        act(controller).newPhone(Self.newPhone)
        act(controller).requestNewCode()
        await waitUntil("等待原请求挂起") { self.heldId(Self.smsSend) != nil }
        let held = try XCTUnwrap(heldId(Self.smsSend))
        act(controller).newPhone(Self.other)
        act(controller).newPhone(Self.newPhone)
        let announcement = controller.state.announce?.id
        WalletStubProtocol.release(held, with: Self.sentCode)
        await waitUntil("切回同一号码时未恢复发码倒计时") {
            !controller.state.newSending && controller.state.newResendLeftSec > 0
        }
        XCTAssertEqual(controller.state.announce?.id, announcement, "不补播旧表单的发码提示")
        XCTAssertFalse(controller.newCodeSendEnabled)
        XCTAssertTrue(controller.state.newCode.isEmpty)
        XCTAssertTrue(binds.isEmpty)
    }
}

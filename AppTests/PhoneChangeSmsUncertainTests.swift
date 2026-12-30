@testable import Couli
import Login
import Me
import MeCore
import XCTest

/// BR-ID-05 细则「供应商拒绝时的返回」在换号两步的表现：重发得到 50401 时旧码已作废，要清空；断连与 50001 保留旧码。
/// 第 1 步走钱包的 step_up 发码，第 2 步走绑手机的 bind 发码，两条路径分别覆盖。
@MainActor
final class PhoneChangeSmsUncertainTests: App13a2TestCase {
    private static let sentOK = code(0, #"{"resend_after_sec":60,"expires_in_sec":300}"#)

    // MARK: - 50401

    func testCurrentPhoneTimeoutOnResendDiscardsPreviousDigits() async throws {
        let opened = try await openStep1()
        let (clock, controller) = (opened.clock, opened.controller)
        defer { close(opened) }
        await resendOld(controller, clock, reply: Self.code(50401))
        XCTAssertTrue(controller.state.oldCode.isEmpty, "50401 后旧码已作废，不能与新码拼接")
        XCTAssertEqual(controller.state.oldResendLeftSec, 0, "供应商超时不起重发倒计时")
        let edit = controller.codeEditor(version: controller.state.version)
        edit(controller.state.oldCode + "6")
        XCTAssertEqual(controller.state.oldCode, "6")
        XCTAssertFalse(controller.state.verifying)
        await settle()
        XCTAssertTrue(sent(Self.stepUpVerify).isEmpty, "只输入新码第一位时不能验证")
        guard sent(Self.stepUpVerify).isEmpty else { return }
        edit("678901")
        await waitUntil("超时后收到的新码应能验证") { controller.state.step == .step2 }
        XCTAssertEqual(sent(Self.stepUpVerify).map { $0.json["code"] as? String }, ["678901"])
    }

    func testNewPhoneTimeoutOnResendDiscardsPreviousDigits() async throws {
        let opened = try await openStep2()
        let (clock, controller) = (opened.clock, opened.controller)
        defer { close(opened) }
        await resendNew(controller, clock, reply: Self.code(50401))
        XCTAssertTrue(controller.state.newCode.isEmpty, "50401 后旧码已作废，不能与新码拼接")
        XCTAssertEqual(controller.state.newResendLeftSec, 0, "供应商超时不起重发倒计时")
        let edit = controller.codeEditor(version: controller.state.version)
        edit(controller.state.newCode + "6")
        XCTAssertEqual(controller.state.newCode, "6")
        XCTAssertFalse(controller.state.submitting)
        await settle()
        XCTAssertTrue(binds.isEmpty, "只输入新码第一位时不能提交")
        guard binds.isEmpty else { return }
        edit("678901")
        await waitUntil("超时后收到的新码应能提交") { controller.state.step == .done }
        XCTAssertEqual(binds.map { $0.json["code"] as? String }, ["678901"])
        XCTAssertEqual(binds.first?.header("X-Step-Up-Token"), Self.stepToken)
    }

    // MARK: - 断连与 50001

    func testCurrentPhoneKeepsDigitsWhenResendDisconnects() async throws {
        try await checkOldKept(.disconnect)
    }

    func testCurrentPhoneKeepsDigitsWhenResendFails() async throws {
        try await checkOldKept(Self.code(50001))
    }

    func testNewPhoneKeepsDigitsWhenResendDisconnects() async throws {
        try await checkNewKept(.disconnect)
    }

    func testNewPhoneKeepsDigitsWhenResendFails() async throws {
        try await checkNewKept(Self.code(50001))
    }

    private func checkOldKept(_ reply: WalletStubProtocol.Reply) async throws {
        let opened = try await openStep1()
        let (clock, controller) = (opened.clock, opened.controller)
        defer { close(opened) }
        await resendOld(controller, clock, reply: reply)
        XCTAssertEqual(controller.state.oldCode, "12345", "旧码仍可能有效，不能抹掉")
        XCTAssertNotNil(controller.state.oldError, "失败须有反馈")
        XCTAssertTrue(sent(Self.stepUpVerify).isEmpty)
        controller.codeEditor(version: controller.state.version)("123456")
        await waitUntil("补完旧码应能验证") { controller.state.step == .step2 }
        XCTAssertEqual(sent(Self.stepUpVerify).map { $0.json["code"] as? String }, ["123456"])
    }

    private func checkNewKept(_ reply: WalletStubProtocol.Reply) async throws {
        let opened = try await openStep2()
        let (clock, controller) = (opened.clock, opened.controller)
        defer { close(opened) }
        await resendNew(controller, clock, reply: reply)
        XCTAssertEqual(controller.state.newCode, "12345", "旧码仍可能有效，不能抹掉")
        XCTAssertNotNil(controller.state.notice, "失败须有反馈")
        XCTAssertTrue(binds.isEmpty)
        controller.codeEditor(version: controller.state.version)("123456")
        await waitUntil("补完旧码应能提交") { controller.state.step == .done }
        XCTAssertEqual(binds.map { $0.json["code"] as? String }, ["123456"])
    }
}

private extension PhoneChangeSmsUncertainTests {
    struct Opened {
        let app: App13a2Fixture
        let clock: StepClock
        let controller: PhoneChangeController
    }

    func close(_ opened: Opened) {
        opened.controller.leave()
        withExtendedLifetime(opened.app) {}
    }

    func openPage() async throws -> Opened {
        let app = fixture()
        let clock = StepClock()
        app.wallet.clock = { clock.now }
        app.bind.clock = { clock.now }
        script.on(Self.smsSend, Self.sentOK)
        let (_, controller) = try await enter(app)
        return Opened(app: app, clock: clock, controller: controller)
    }

    /// 第 1 步：首次发码成功并输入五位。
    func openStep1() async throws -> Opened {
        let opened = try await openPage()
        let controller = opened.controller
        act(controller).requestOldCode()
        await waitUntil("当前号首次发码未成功") {
            !controller.state.oldSending && controller.state.oldResendLeftSec > 0
        }
        controller.codeEditor(version: controller.state.version)("12345")
        XCTAssertEqual(controller.state.oldCode, "12345")
        return opened
    }

    /// 第 2 步：新号首次发码成功并输入五位。
    func openStep2() async throws -> Opened {
        let opened = try await openPage()
        let controller = opened.controller
        await passStep1(controller)
        act(controller).newPhone(Self.newPhone)
        act(controller).requestNewCode()
        await waitUntil("新号首次发码未成功") {
            !controller.state.newSending && controller.state.newResendLeftSec > 0
        }
        controller.codeEditor(version: controller.state.version)("12345")
        XCTAssertEqual(controller.state.newCode, "12345")
        return opened
    }

    func resendOld(_ controller: PhoneChangeController, _ clock: StepClock,
                   reply: WalletStubProtocol.Reply) async {
        clock.now += 61000
        await waitUntil("当前号冷却未结束") { controller.oldCodeSendEnabled }
        script.on(Self.smsSend, reply)
        act(controller).requestOldCode()
        await waitUntil("当前号重发未落定") { self.stepSms.count == 2 && !controller.state.oldSending }
        XCTAssertEqual(controller.state.step, .step1)
    }

    func resendNew(_ controller: PhoneChangeController, _ clock: StepClock,
                   reply: WalletStubProtocol.Reply) async {
        clock.now += 61000
        await waitUntil("新号冷却未结束") {
            controller.state.newResendLeftSec == 0 && controller.newCodeSendEnabled
        }
        script.on(Self.smsSend, reply)
        act(controller).requestNewCode()
        await waitUntil("新号重发未落定") { self.bindSms.count == 2 && !controller.state.newSending }
        XCTAssertEqual(controller.state.step, .step2)
    }
}

@testable import Couli
import Login
import Me
import MeCore
import XCTest

/// 换号两步都用六格输入框绑定的编辑回调。新短信到达后，下一位只能算作新码的第一位。
@MainActor
final class PhoneChangeResendInputTests: App13a2TestCase {
    private func open(_ app: App13a2Fixture, clock: StepClock) async throws -> PhoneChangeController {
        app.wallet.clock = { clock.now }
        app.bind.clock = { clock.now }
        script.ok(Self.smsSend, #"{"resend_after_sec":60,"expires_in_sec":300}"#)
        let (_, controller) = try await enter(app)
        return controller
    }

    func testCurrentPhoneResendDiscardsFiveDigitsBeforeAutoVerification() async throws {
        let app = fixture()
        let clock = StepClock()
        let controller = try await open(app, clock: clock)
        defer {
            controller.leave()
            withExtendedLifetime(app) {}
        }
        act(controller).requestOldCode()
        await waitUntil("当前号首次发码未成功") {
            !controller.state.oldSending && controller.state.oldResendLeftSec > 0
        }
        controller.codeEditor(version: controller.state.version)("12345")
        XCTAssertEqual(controller.state.oldCode, "12345")
        XCTAssertFalse(controller.oldCodeSendEnabled)
        clock.now += 61_000
        await waitUntil("当前号冷却未结束") { controller.oldCodeSendEnabled }
        act(controller).requestOldCode()
        await waitUntil("当前号重发未成功") {
            self.stepSms.count == 2 && !controller.state.oldSending && controller.state.oldResendLeftSec > 0
        }
        XCTAssertTrue(controller.state.oldCode.isEmpty, "成功重发后不能保留旧码的前五位")
        let edit = controller.codeEditor(version: controller.state.version)
        edit(controller.state.oldCode + "6")
        XCTAssertEqual(controller.state.oldCode, "6")
        XCTAssertFalse(controller.state.verifying)
        await settle()
        XCTAssertTrue(sent(Self.stepUpVerify).isEmpty, "仅输入一位就验证了上一条短信的残码")
        edit("678901")
        await waitUntil("完整新码未能自动验证") { controller.state.step == .step2 }
        XCTAssertEqual(sent(Self.stepUpVerify).map { $0.json["code"] as? String }, ["678901"])
        XCTAssertTrue(controller.hasStepToken)
        XCTAssertTrue(binds.isEmpty)
    }

    func testNewPhoneResendDiscardsFiveDigitsBeforeAutoBinding() async throws {
        let app = fixture()
        let clock = StepClock()
        let controller = try await open(app, clock: clock)
        defer {
            controller.leave()
            withExtendedLifetime(app) {}
        }
        await passStep1(controller)
        act(controller).newPhone(Self.newPhone)
        act(controller).requestNewCode()
        await waitUntil("新号首次发码未成功") {
            controller.state.newCodeSent && !controller.state.newSending && controller.state.newResendLeftSec > 0
        }
        controller.codeEditor(version: controller.state.version)("12345")
        XCTAssertEqual(controller.state.newCode, "12345")
        XCTAssertFalse(controller.newCodeSendEnabled)
        clock.now += 61_000
        await waitUntil("新号冷却未结束") {
            controller.state.newResendLeftSec == 0 && controller.newCodeSendEnabled
        }
        act(controller).requestNewCode()
        await waitUntil("新号重发未成功") {
            self.bindSms.count == 2 && !controller.state.newSending && controller.state.newResendLeftSec > 0
        }
        XCTAssertTrue(controller.state.newCode.isEmpty, "成功重发后不能保留旧码的前五位")
        let edit = controller.codeEditor(version: controller.state.version)
        edit(controller.state.newCode + "6")
        XCTAssertEqual(controller.state.newCode, "6")
        XCTAssertFalse(controller.state.submitting)
        await settle()
        XCTAssertTrue(binds.isEmpty, "仅输入一位就提交了上一条短信的残码")
        edit("678901")
        await waitUntil("完整新码未能自动提交") { controller.state.step == .done }
        XCTAssertEqual(binds.map { $0.json["code"] as? String }, ["678901"])
        XCTAssertEqual(binds.first?.json["phone"] as? String, Self.newPhone)
        XCTAssertEqual(binds.first?.header("X-Step-Up-Token"), Self.stepToken)
        XCTAssertEqual(sent(Self.stepUpVerify).count, 1)
    }
}

@testable import Couli
import Login
import Me
import MeCore
import Router
import SwiftUI
import UIKit
import XCTest

/// 由系统输入框驱动普通绑手机、换号两步，不直接调用控制器的验证或提交方法来代替输入。
@MainActor
final class AccountPhoneCodeEntryTests: App13a2TestCase {
    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
        script.ok(Self.smsSend, #"{"resend_after_sec":60,"expires_in_sec":300}"#)
    }

    func testCurrentNumberRejectsSevenThenVerifiesTypedAndPastedCodesExactlyOnce() async throws {
        script.on(Self.stepUpVerify, Self.code(20002), Self.token(Self.stepToken))
        let app = fixture()
        let (canvas, controller) = try await mountChange(app)
        defer {
            canvas.close()
            withExtendedLifetime(app) {}
        }
        try await tap("phoneChange.getCode", in: canvas)
        XCTAssertGreaterThan(controller.state.oldResendLeftSec, 0)
        try await rejectSeven(in: canvas, endpoint: Self.stepUpVerify)
        try await typeSix(in: canvas, endpoint: Self.stepUpVerify)
        let failed = await canvas.wait(3) { _ in controller.state.oldError?.key == "error.20002" }
        XCTAssertTrue(failed)
        XCTAssertEqual(controller.state.oldCode, "")
        try await checkClearedAndFocused(in: canvas)
        try await replacePartial(in: canvas, endpoint: Self.stepUpVerify)
        let passed = await canvas.wait(3) { _ in controller.state.step == .step2 }
        XCTAssertTrue(passed)
        let verify = sent(Self.stepUpVerify)
        XCTAssertEqual(verify.map { $0.json["code"] as? String }, ["123456", "456789"])
        XCTAssertTrue(verify.allSatisfy { $0.json["action"] as? String == "phone_change" && $0.json["summary"] == nil })
        XCTAssertEqual(stepSms.count, 1)
        XCTAssertTrue(binds.isEmpty)
        XCTAssertTrue(controller.hasStepToken)
        act(controller).back()
        assertBackAtCurrent(controller)
    }

    func testNewNumberUsesLocalTargetAndPastedCodeWithCurrentStepToken() async throws {
        script.on(Self.bindWrite, Self.code(20002))
        let app = fixture()
        let (canvas, controller) = try await mountChange(app)
        defer {
            canvas.close()
            withExtendedLifetime(app) {}
        }
        await passStep1(controller)
        try await sendToLocalNumber("phoneChange.getCode", in: canvas)
        XCTAssertTrue(controller.state.newCodeSent)
        try await rejectSeven(in: canvas, endpoint: Self.bindWrite)
        try await replacePartial(in: canvas, endpoint: Self.bindWrite)
        let failed = await canvas.wait(3) { _ in controller.state.codeError?.key == "error.20002" }
        XCTAssertTrue(failed)
        XCTAssertEqual(controller.state.newCode, "")
        try await checkClearedAndFocused(in: canvas)
        XCTAssertEqual(binds.count, 1)
        let request = try XCTUnwrap(binds.first)
        XCTAssertEqual(request.json["code"] as? String, "456789")
        XCTAssertEqual(request.json["phone"] as? String, Self.newPhone)
        XCTAssertEqual(request.header("X-Step-Up-Token"), Self.stepToken)
        XCTAssertFalse(try XCTUnwrap(request.header("Idempotency-Key")).isEmpty)
        XCTAssertEqual(bindSms.count, 1)
        XCTAssertGreaterThan(controller.state.newResendLeftSec, 0)
        act(controller).back()
        assertBackAtCurrent(controller)
    }

    func testBindingRejectsSevenThenReplacesPartialAndClearsWrongAndExpiredCodes() async throws {
        script.on(Self.bindWrite, Self.code(20002), Self.code(20003))
        script.ok(Self.meRead, MeSamples.me(phoneBound: false))
        let app = make(phoneKnown: false)
        let (canvas, controller) = try await mountBinding(app)
        defer {
            canvas.close()
            withExtendedLifetime(app) {}
        }
        try await sendToLocalNumber("bindPhone.getCode", in: canvas)
        try await rejectSeven(in: canvas, endpoint: Self.bindWrite)
        try await replacePartial(in: canvas, endpoint: Self.bindWrite)
        let rejected = await canvas.wait(3) { _ in controller.codeError != nil && !controller.submitting }
        XCTAssertTrue(rejected)
        XCTAssertEqual(controller.code, "")
        try await checkClearedAndFocused(in: canvas)
        try await typeSix(in: canvas, endpoint: Self.bindWrite)
        let expired = await canvas.wait(3) { _ in controller.codeError != nil && self.binds.count == 2 }
        XCTAssertTrue(expired)
        XCTAssertEqual(controller.code, "")
        XCTAssertEqual(try field(.oneTimeCode, in: canvas).text ?? "", "")
        XCTAssertGreaterThan(controller.resendRemaining, 0)
        XCTAssertEqual(bindSms.count, 1)
        XCTAssertEqual(binds.map { $0.json["code"] as? String }, ["456789", "123456"])
        XCTAssertTrue(binds.allSatisfy { $0.json["phone"] as? String == Self.newPhone })
        XCTAssertTrue(binds.allSatisfy { $0.header("X-Step-Up-Token") == nil })
        XCTAssertTrue(sent(Self.stepUpVerify).isEmpty)
    }

    func testBindingChangingTargetDiscardsPartialCodeAndRestoresOnlyOriginalCooldown() async throws {
        script.ok(Self.meRead, MeSamples.me(phoneBound: false))
        let app = make(phoneKnown: false)
        let (canvas, controller) = try await mountBinding(app)
        defer {
            canvas.close()
            withExtendedLifetime(app) {}
        }
        try await sendToLocalNumber("bindPhone.getCode", in: canvas)
        let input = try field(.oneTimeCode, in: canvas)
        _ = input.becomeFirstResponder()
        input.insertText("98")
        await canvas.pump()
        XCTAssertEqual(controller.code, "98")
        controller.setPhone("13600004411")
        XCTAssertTrue(controller.code.isEmpty)
        XCTAssertNil(controller.codeError)
        XCTAssertFalse(controller.canSubmit)
        XCTAssertEqual(controller.resendRemaining, 0)
        controller.setPhone(Self.newPhone)
        XCTAssertGreaterThan(controller.resendRemaining, 0)
        XCTAssertFalse(controller.canSendCode)
        XCTAssertTrue(controller.code.isEmpty)
        XCTAssertEqual(bindSms.count, 1)
        XCTAssertTrue(binds.isEmpty)
    }
}

private extension AccountPhoneCodeEntryTests {
    func assertBackAtCurrent(_ controller: PhoneChangeController) {
        XCTAssertEqual(controller.state.step, .step1)
        XCTAssertFalse(controller.hasStepToken)
        XCTAssertTrue(controller.state.newCode.isEmpty)
        XCTAssertFalse(controller.state.newCodeSent)
        XCTAssertTrue(controller.state.oldCode.isEmpty)
        XCTAssertGreaterThan(controller.state.oldResendLeftSec, 0)
        XCTAssertFalse(controller.oldCodeSendEnabled)
    }

    func mountChange(_ app: App13a2Fixture) async throws -> (A11yCanvas, PhoneChangeController) {
        let settings = try await settings(app)
        let destination = try XCTUnwrap(app.router.path.last { $0.route == "Settings" })
        let page = NavigationStack { MeRouteView(destination: destination).environmentObject(app.me) }
        let canvas = A11yCanvas(AnyView(page))
        await canvas.pump()
        SettingsActions.make(settings, settings.state).row(try phoneRow(settings))
        let controller = try XCTUnwrap(settings.phoneChange)
        await canvas.pump()
        return (canvas, controller)
    }

    func mountBinding(_ app: MeAppFixture) async throws -> (A11yCanvas, BindPhoneController) {
        app.router.open(RouteRequest(route: RoutePolicy.bindPhone, from: .inApp))
        let destination = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(destination.route, RoutePolicy.bindPhone)
        let entry = app.login.bindEntry(for: destination)
        app.login.scenePhaseChanged(active: true)
        let canvas = A11yCanvas(AnyView(BindPhoneScreen(entry: entry, texts: app.login.texts)))
        await canvas.pump()
        return (canvas, entry.controller)
    }

    func field(_ type: UITextContentType, in canvas: A11yCanvas) throws -> UITextField {
        let fields = BindPhoneLayoutCanvas.all(canvas.window).compactMap { $0 as? UITextField }
            .filter { $0.textContentType == type }
        XCTAssertEqual(fields.count, 1)
        let field = try XCTUnwrap(fields.first)
        XCTAssertEqual(field.keyboardType, type == .oneTimeCode ? .numberPad : .phonePad)
        return field
    }

    func tap(_ id: String, in canvas: A11yCanvas) async throws {
        let ready = await canvas.wait(3) { $0.contains { $0.id == id && !$0.traits.contains(.notEnabled) } }
        XCTAssertTrue(ready, "未找到可用的 \(id)")
        let button = try XCTUnwrap(A11yTree.node(id, in: canvas.root))
        XCTAssertTrue(A11yTree.activate(button))
        await canvas.pump()
    }

    func sendToLocalNumber(_ id: String, in canvas: A11yCanvas) async throws {
        await canvas.pump()
        let phone = try field(.telephoneNumber, in: canvas)
        _ = phone.becomeFirstResponder()
        phone.insertText("+86 139-0000-1234")
        await canvas.pump()
        canvas.window.endEditing(true)
        await canvas.pump()
        XCTAssertEqual(phone.text, Self.newPhone)
        try await tap(id, in: canvas)
        XCTAssertEqual(bindSms.map { $0.json["phone"] as? String }, [Self.newPhone])
    }

    func rejectSeven(in canvas: A11yCanvas, endpoint: String) async throws {
        let input = try field(.oneTimeCode, in: canvas)
        _ = input.becomeFirstResponder()
        input.insertText("1234567")
        await canvas.pump()
        XCTAssertNotEqual(input.text?.count, 6, "不能把七位截成六位")
        XCTAssertTrue(sent(endpoint).isEmpty, "七位不能提交")
        if !(input.text ?? "").isEmpty {
            input.selectAll(nil)
            input.deleteBackward()
            await canvas.pump()
        }
    }

    func typeSix(in canvas: A11yCanvas, endpoint: String) async throws {
        let before = sent(endpoint).count
        let input = try field(.oneTimeCode, in: canvas)
        _ = input.becomeFirstResponder()
        input.insertText("12345")
        await canvas.pump()
        XCTAssertEqual(sent(endpoint).count, before, "未输满不得提交")
        input.insertText("6")
    }

    func replacePartial(in canvas: A11yCanvas, endpoint: String) async throws {
        let before = sent(endpoint).count
        let input = try field(.oneTimeCode, in: canvas)
        _ = input.becomeFirstResponder()
        input.insertText("98")
        await canvas.pump()
        XCTAssertEqual(input.text, "98")
        XCTAssertEqual(sent(endpoint).count, before)
        input.insertText("456789")
    }

    func checkClearedAndFocused(in canvas: A11yCanvas) async throws {
        await canvas.pump()
        let field = try field(.oneTimeCode, in: canvas)
        XCTAssertEqual(field.text ?? "", "")
        XCTAssertTrue(field.isFirstResponder, "输错后焦点仍在验证码框")
    }
}

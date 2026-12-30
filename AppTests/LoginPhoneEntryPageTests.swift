@testable import Couli
import DesignSystem
import Login
import SwiftUI
import UIKit
import XCTest

/// UI-r4。真实 LoginView、系统输入框、无障碍树与内存服务，整个流程都不连外网。
@MainActor
final class LoginPhoneEntryPageTests: LoginRateLimitWaitPageCase {
    private let smsPath = "/v1/auth/sms-codes"
    private let loginPath = "/v1/auth/login/sms"

    func testOnlyShowsThePendingInvitationAndRemovalAffectsTheSubmittedCode() async throws {
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let invite = PendingInviteCode()
        rig.service.pendingInvite = invite
        let canvas = await mount(rig)
        XCTAssertNil(node("login.inviteEntry", in: canvas))
        XCTAssertNil(node("login.invite", in: canvas))
        XCTAssertNil(node("login.pendingInvite", in: canvas))
        invite.set("K7M2QX")
        let shown = await canvas.wait { $0.contains { $0.id == "login.pendingInvite" && $0.label.contains("K7M2QX") } }
        XCTAssertTrue(shown)
        invite.set("K7M3QX")
        await canvas.pump()
        XCTAssertTrue(try XCTUnwrap(node("login.pendingInvite", in: canvas)).label.contains("K7M3QX"))
        XCTAssertTrue(A11yTree.activate(try XCTUnwrap(node("login.removeInvite", in: canvas))))
        await canvas.pump()
        XCTAssertNil(node("login.pendingInvite", in: canvas))
        XCTAssertNil(invite.peek())
        XCTAssertTrue(requests("POST", smsPath).isEmpty)
        XCTAssertTrue(requests("POST", loginPath).isEmpty)
    }

    private func field(_ type: UITextContentType, in canvas: A11yCanvas) throws -> UITextField {
        let fields = BindPhoneLayoutCanvas.all(canvas.window).compactMap { $0 as? UITextField }
            .filter { $0.textContentType == type }
        XCTAssertEqual(fields.count, 1, "需要且只需要一个可自动填充的系统输入框")
        return try XCTUnwrap(fields.first)
    }

    func testLocalPhoneLabelAndNoReservedPrefixColumn() async throws {
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let canvas = await mount(rig)
        XCTAssertNil(node("login.settings", in: canvas), "登录弹层不应插入全局设置入口")
        let close = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.isButton && $0.id == "login.close" })
        XCTAssertEqual(close.label, rig.texts.text(LoginKeys.close))
        let title = try XCTUnwrap(node("login.title", in: canvas))
        XCTAssertLessThan(close.frame.maxY, title.frame.minY, "首屏标题与关闭控件不能重叠")
        let phone = try XCTUnwrap(A11yTree.node("login.phone", in: canvas.root))
        XCTAssertEqual(phone.label, rig.texts.text(LoginKeys.phoneLabel), "读屏只读手机号，不带区号")
        let input = try field(.telephoneNumber, in: canvas)
        XCTAssertEqual(input.keyboardType, .phonePad)
        let rect = input.convert(input.bounds, to: canvas.window)
        let send = try XCTUnwrap(node("login.getCode", in: canvas))
        // 与通栏发码按钮对齐。仅容许正常的输入框内边距，不能为区号与分隔线另留一列。
        XCTAssertLessThanOrEqual(rect.minX - send.frame.minX, CouliHitTarget.minimum)
    }

    func testAutofillReplacesInternationalFormatWhileKeyboardStaysOpen() async throws {
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let canvas = await mount(rig)
        let input = try field(.telephoneNumber, in: canvas)
        XCTAssertTrue(input.becomeFirstResponder())
        input.insertText("+86 138-0000-5678")
        await canvas.pump()
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertEqual(input.text, Self.phoneA)
        try assertSendEnabled(true, in: canvas)
        input.deleteBackward()
        await canvas.pump()
        XCTAssertEqual(input.text, String(Self.phoneA.dropLast()))
        try assertSendEnabled(false, in: canvas)
    }

    func testCompletePasteNormalizesWithoutClippingUnrecognizedInput() async throws {
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let canvas = await mount(rig)
        let local = "13800005678"
        let cases = [
            ("+86 138-0000-5678", local), ("0086" + local, local), ("86" + local, local),
            ("＋８６\u{3000}１３８００００５６７８", local), ("138\u{200B}0000\u{2014}5678", local),
            ("+86 138", "+86 138"), ("+86" + local + "9", "+86" + local + "9"),
            ("99" + local, "99" + local), ("+86 12800005678", "+86 12800005678"),
            ("13800005O78", "13800005O78"),
        ]
        for (raw, expected) in cases {
            try await type(raw, in: canvas)
            let input = try field(.telephoneNumber, in: canvas)
            XCTAssertEqual(input.text, expected, "粘贴完整合法号码才可去区号，错误内容保留给用户修改")
            try await tap("login.phoneClear", in: canvas)
        }
        XCTAssertTrue(requests("POST", smsPath).isEmpty)
    }

    func testSendButtonTracksNumberValidityIndependentlyOfConsent() async throws {
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let canvas = await mount(rig)
        try assertSendEnabled(false, in: canvas)
        for invalid in ["138", "12800005678", "9913800005678"] {
            try await type(invalid, in: canvas)
            try assertSendEnabled(false, in: canvas)
            try await tap("login.phoneClear", in: canvas)
        }
        try await type(Self.phoneA, in: canvas)
        try assertSendEnabled(true, in: canvas)
        let consent = try XCTUnwrap(node("login.agreeCheckbox", in: canvas))
        XCTAssertFalse(consent.traits.contains(.selected))
        try await tap("login.getCode", in: canvas)
        let opened = await canvas.wait { $0.contains { $0.id == "login.confirm.agreement" } }
        XCTAssertTrue(opened)
        XCTAssertTrue(requests("POST", smsPath).isEmpty)
        let cancel = try XCTUnwrap(A11yTree.element(labelled: rig.texts.text(LoginKeys.confirmCancel), in: canvas.root))
        XCTAssertTrue(A11yTree.activate(cancel))
        let restored = await canvas.wait { $0.contains { $0.id == "login.agreeCheckbox" && $0.isElement } }
        XCTAssertTrue(restored)
        XCTAssertEqual(try field(.telephoneNumber, in: canvas).text, Self.phoneA)
        XCTAssertFalse(try XCTUnwrap(node("login.agreeCheckbox", in: canvas)).traits.contains(.selected))
        try await tap("login.phoneClear", in: canvas)
        try assertSendEnabled(false, in: canvas)
        XCTAssertTrue(requests("POST", smsPath).isEmpty)
    }

    private func assertSendEnabled(_ expected: Bool, in canvas: A11yCanvas,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
        let button = try XCTUnwrap(node("login.getCode", in: canvas), file: file, line: line)
        XCTAssertEqual(!button.traits.contains(.notEnabled), expected, file: file, line: line)
    }

    func testSixthDigitSubmitsOnceAndWrongCodeCanBeReplaced() async throws {
        script.fail("POST " + loginPath, 20002)
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let canvas = await mount(rig)
        try await requestCode(Self.phoneA, in: canvas)
        let entered = await canvas.wait { $0.contains { $0.id == "login.code" } }
        XCTAssertTrue(entered)
        XCTAssertNil(node("login.agreeCheckbox", in: canvas), "验证码页无需再次勾选")
        XCTAssertNil(node("login.submit", in: canvas), "验证码输满自动提交")
        let input = try field(.oneTimeCode, in: canvas)
        XCTAssertEqual(input.keyboardType, .numberPad)
        _ = input.becomeFirstResponder()
        input.insertText("12345")
        await canvas.pump()
        XCTAssertTrue(requests("POST", loginPath).isEmpty)

        input.insertText("6")
        let failed = await canvas.wait { $0.contains { $0.id == "login.codeError" } }
        XCTAssertTrue(failed, "最后一位输入后直接提交并呈现服务端的验证码错误")
        let first = try XCTUnwrap(requests("POST", loginPath).first)
        XCTAssertEqual(first.json["code"] as? String, "123456")
        XCTAssertEqual(first.json["phone"] as? String, Self.phoneA)
        let fresh = try field(.oneTimeCode, in: canvas)
        XCTAssertTrue((fresh.text ?? "").isEmpty, "输错后应当能直接输入下一组验证码")
        XCTAssertTrue(fresh.isFirstResponder, "清空错误码后继续在验证码框输入")
        XCTAssertEqual(requests("POST", loginPath).count, 1)

        let success = "{\"user_id\":\"user-a\",\"is_new_user\":false,\"tokens\":{\"access_token\":\"at-sms\","
            + "\"refresh_token\":\"rt-sms\",\"session_scope\":\"full\"}}"
        script.ok("POST " + loginPath, success)
        fresh.insertText("98")
        await canvas.pump()
        fresh.insertText("456789")
        let loggedIn = await canvas.wait { _ in rig.fixture.tokens.accessToken == "at-sms" }
        XCTAssertTrue(loggedIn, "自动填充完整六位应替换部分输入并登录")
        XCTAssertEqual(requests("POST", loginPath).map { $0.json["code"] as? String }, ["123456", "456789"])
        XCTAssertEqual(requests("POST", smsPath).count, 1, "输错不重发短信")
    }

    func testSevenDigitPasteNeverSubmitsTruncatedCode() async throws {
        script.fail("POST " + loginPath, 20002)
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let canvas = await mount(rig)
        try await requestCode(Self.phoneA, in: canvas)
        let entered = await canvas.wait { $0.contains { $0.id == "login.code" } }
        XCTAssertTrue(entered)
        let input = try field(.oneTimeCode, in: canvas)
        _ = input.becomeFirstResponder()
        input.insertText("1234567")
        await canvas.pump()
        XCTAssertTrue(requests("POST", loginPath).isEmpty, "不能把粘贴的七位截成六位提交")
        XCTAssertNotEqual(input.text?.count, 6)
        input.insertText("1")
        await canvas.pump()
        input.selectAll(nil)
        input.insertText("1234567")
        await canvas.pump()
        XCTAssertTrue(requests("POST", loginPath).isEmpty, "全选替换后不能误把与原文相同的首位剔除")
        XCTAssertNotEqual(input.text?.count, 6)
    }
}

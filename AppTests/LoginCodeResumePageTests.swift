@testable import Couli
import Login
import SwiftUI
import UIKit
import XCTest

/// 真实 LoginView、NavigationStack 和本机假服务。只推进服务时钟，不直接切换页面模型的步骤。
@MainActor
final class LoginCodeResumePageTests: LoginRateLimitWaitPageCase {
    private let smsPath = "/v1/auth/sms-codes"
    private let resumeID = "login.continueCode"
    private let sendID = "login.getCode"

    func testBackDuringCooldownHasOnePrimaryResumeWithoutSendingAgain() async throws {
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let canvas = try await openCode(rig)
        let input = try field(.oneTimeCode, in: canvas)
        _ = input.becomeFirstResponder()
        input.insertText("123")
        await canvas.pump()
        XCTAssertEqual(input.text, "123")
        rig.advance(11)
        try await popCode(in: canvas)
        try assertPhone(Self.phoneA, agreed: true, in: canvas)
        try assertResumeOnly(in: canvas)
        try await tap(resumeID, in: canvas)
        await expect("login.countdown", label: rig.countdownText(49), enabled: true, in: canvas,
                     "继续使用第一次发码的剩余时间")
        XCTAssertTrue((try field(.oneTimeCode, in: canvas).text ?? "").isEmpty, "不能沿用返回前的半段输入")
        assertSends([Self.phoneA])
    }

    func testDecliningResumeKeepsNumberUncheckedAndRequiresConsentAgain() async throws {
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let canvas = try await openCode(rig)
        try await popCode(in: canvas)
        try await tap("login.agreeCheckbox", in: canvas)
        try assertPhone(Self.phoneA, agreed: false, in: canvas)
        try await requestResumeDecision(rig, in: canvas)
        try await choose(LoginKeys.confirmCancel, rig: rig, in: canvas)
        try assertPhone(Self.phoneA, agreed: false, in: canvas)
        try assertResumeOnly(in: canvas)
        XCTAssertNil(node("login.code", in: canvas))
        assertSends([Self.phoneA])

        try await requestResumeDecision(rig, in: canvas)
        try await choose(LoginKeys.confirmLogin, rig: rig, in: canvas)
        try await waitForCode(in: canvas)
        assertSends([Self.phoneA])
        try await popCode(in: canvas)
        try assertPhone(Self.phoneA, agreed: true, in: canvas)
    }

    func testAfterCooldownContinueAndNewSendAreDistinctActions() async throws {
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let canvas = try await openCode(rig)
        try await popCode(in: canvas)
        rig.advance(60)
        await expect(sendID, label: rig.getCodeText, enabled: true, in: canvas, "重发冷却已过")
        await expect(resumeID, label: rig.texts.text(LoginKeys.codeContinue), enabled: true, in: canvas,
                     "五分钟内仍然可以使用原验证码")
        try await tap(resumeID, in: canvas)
        try await waitForCode(in: canvas)
        await expect("login.resend", label: rig.resendText, enabled: true, in: canvas, "继续输入不启动新倒计时")
        assertSends([Self.phoneA])
        try await popCode(in: canvas)

        try await tap(sendID, in: canvas)
        try await waitForCode(in: canvas)
        await expect("login.countdown", label: rig.countdownText(60), enabled: true, in: canvas, "新码重置倒计时")
        assertSends([Self.phoneA, Self.phoneA])
    }

    func testSwitchingNumberNeverOffersThePreviousNumbersCode() async throws {
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let canvas = try await openCode(rig)
        try await popCode(in: canvas)
        try await switchPhone(to: Self.phoneB, in: canvas)
        try assertPhone(Self.phoneB, agreed: true, in: canvas)
        XCTAssertNil(node(resumeID, in: canvas))
        await expect(sendID, label: rig.getCodeText, enabled: true, in: canvas, "新号码没有旧号码的冷却")
        try await switchPhone(to: Self.phoneA, in: canvas)
        try assertResumeOnly(in: canvas)
        try await switchPhone(to: Self.phoneB, in: canvas)
        try await tap(sendID, in: canvas)
        try await waitForCode(in: canvas)
        assertSends([Self.phoneA, Self.phoneB])
    }

    func testResumeDisappearsAtFiveMinutesWithoutEditingThePhone() async throws {
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let canvas = try await openCode(rig)
        try await popCode(in: canvas)
        rig.advance(299)
        await expect(sendID, label: rig.getCodeText, enabled: true, in: canvas, "倒计时结束")
        XCTAssertNotNil(node(resumeID, in: canvas), "最后一秒仍可继续")
        rig.advance(1)
        let expired = await canvas.wait(4) { nodes in
            let ids = nodes.filter(\.isElement).map(\.id)
            return ids.contains(self.sendID) && !ids.contains(self.resumeID)
        }
        XCTAssertTrue(expired, "无需触碰输入框，满五分钟就应收起继续入口\(scene(canvas))")
        await expect(sendID, label: rig.getCodeText, enabled: true, in: canvas, "旧码失效仍可获取新码")
        assertSends([Self.phoneA])
    }

    func testPhonePageOnlyOffersAvailableProvidersWithKeyboardDown() async throws {
        let rig = LoginRateLimitWaitRig(make(account: nil))
        let unavailable = try await phonePage(rig, authorizer: UnavailableWechatAuthorizer())
        let otherMethods = rig.texts.text(LoginKeys.otherMethods)
        XCTAssertFalse(otherMethods.isEmpty)
        XCTAssertNil(A11yTree.node("login.thirdParty", in: unavailable.root))
        XCTAssertNil(A11yTree.element(labelled: otherMethods, in: unavailable.root))
        XCTAssertNil(node("login.wechat", in: unavailable))
        XCTAssertNil(node("login.apple", in: unavailable))
        await close(unavailable)

        let enabled = AppFakeAuthorizer(OAuthProvider.wechat)
        let available = try await phonePage(rig, authorizer: enabled)
        XCTAssertNotNil(A11yTree.element(labelled: otherMethods, in: available.root))
        await expect("login.wechat", label: rig.texts.text(LoginKeys.wechat), enabled: true, in: available,
                     "可用的第三方登录方式应当出现")
        XCTAssertNil(node("login.apple", in: available), "未配置的提供方不显示")
        XCTAssertFalse(enabled.authorizing)
        XCTAssertTrue(requests("POST", "/v1/auth/oauth-attempts").isEmpty)
        assertSends([])
    }
}

private extension LoginCodeResumePageTests {
    func field(_ type: UITextContentType, in canvas: A11yCanvas) throws -> UITextField {
        let fields = BindPhoneLayoutCanvas.all(canvas.window).compactMap { $0 as? UITextField }
            .filter { $0.textContentType == type }
        XCTAssertEqual(fields.count, 1)
        return try XCTUnwrap(fields.first)
    }

    func openCode(_ rig: LoginRateLimitWaitRig) async throws -> A11yCanvas {
        script.on("POST " + smsPath, rateLimitWaitSentReply())
        let canvas = await mount(rig)
        try await requestCode(Self.phoneA, in: canvas)
        try await waitForCode(in: canvas)
        assertSends([Self.phoneA])
        return canvas
    }

    func navigator(_ root: UIViewController?) -> UINavigationController? {
        guard let root else { return nil }
        if let navigation = root as? UINavigationController, navigation.viewControllers.count > 1 {
            return navigation
        }
        for child in root.children {
            if let navigation = navigator(child) {
                return navigation
            }
        }
        return nil
    }

    func waitForCode(in canvas: A11yCanvas) async throws {
        let entered = await canvas.wait { nodes in
            guard let navigation = self.navigator(canvas.window.rootViewController),
                  navigation.transitionCoordinator == nil else { return false }
            return nodes.contains { $0.id == "login.code" && $0.isElement }
        }
        XCTAssertTrue(entered, "未进入验证码页\(scene(canvas))")
        _ = try field(.oneTimeCode, in: canvas)
    }

    func popCode(in canvas: A11yCanvas) async throws {
        let navigation = try XCTUnwrap(navigator(canvas.window.rootViewController))
        XCTAssertNotNil(navigation.popViewController(animated: false))
        let returned = await canvas.wait { nodes in
            let ids = nodes.filter(\.isElement).map(\.id)
            return ids.contains("login.agreeCheckbox") && !ids.contains("login.code")
        }
        XCTAssertTrue(returned, "系统返回应回到同一份手机号表单\(scene(canvas))")
        await canvas.pump()
    }

    func assertPhone(_ number: String, agreed: Bool, in canvas: A11yCanvas) throws {
        XCTAssertEqual(try field(.telephoneNumber, in: canvas).text, number)
        let consent = try XCTUnwrap(node("login.agreeCheckbox", in: canvas))
        XCTAssertEqual(consent.traits.contains(.selected), agreed)
    }

    func assertResumeOnly(in canvas: A11yCanvas) throws {
        let actions = A11yTree.elements(canvas.root).filter { $0.id == sendID || $0.id == resumeID }
        XCTAssertEqual(actions.map(\.id), [resumeID], "冷却期间只允许一个继续入口\(scene(canvas))")
        let button = try XCTUnwrap(actions.first)
        XCTAssertTrue(button.isButton)
        XCTAssertFalse(button.traits.contains(.notEnabled))
        XCTAssertEqual(button.label, "继续输入验证码")
        let input = try field(.telephoneNumber, in: canvas)
        XCTAssertGreaterThanOrEqual(button.frame.width, input.bounds.width - 1, "继续输入应为通栏主操作")
    }

    func assertSends(_ phones: [String], file: StaticString = #filePath, line: UInt = #line) {
        let requestsSent = requests("POST", smsPath)
        XCTAssertEqual(
            requestsSent.map { $0.json["phone"] as? String },
            phones.map(Optional.some),
            file: file,
            line: line
        )
        XCTAssertTrue(requests("POST", "/v1/auth/login/sms").isEmpty, "未输满验证码不得登录", file: file, line: line)
    }

    func requestResumeDecision(_ rig: LoginRateLimitWaitRig, in canvas: A11yCanvas) async throws {
        try await tap(resumeID, in: canvas)
        let presented = await canvas.wait { nodes in
            let ids = nodes.filter(\.isElement).map(\.id)
            return ids.contains("login.confirm.agreement") && ids.contains("login.confirm.privacy")
                && !ids.contains(self.resumeID) && !ids.contains("login.code")
        }
        XCTAssertTrue(presented, "取消勾选后，继续输入也要重新确认协议")
        XCTAssertNotNil(A11yTree.element(labelled: rig.texts.text(LoginKeys.confirmLogin), in: canvas.root))
        XCTAssertNil(A11yTree.element(labelled: rig.texts.text(LoginKeys.confirmOK), in: canvas.root))
        assertSends([Self.phoneA])
    }

    func choose(_ key: String, rig: LoginRateLimitWaitRig, in canvas: A11yCanvas) async throws {
        let button = try XCTUnwrap(A11yTree.element(labelled: rig.texts.text(key), in: canvas.root))
        XCTAssertTrue(A11yTree.activate(button))
        let dismissed = await canvas.wait { !$0.contains { $0.isElement && $0.id.hasPrefix("login.confirm.") } }
        XCTAssertTrue(dismissed)
        await canvas.pump()
    }

    func phonePage(_ rig: LoginRateLimitWaitRig, authorizer: ThirdPartyAuthorizer) async throws -> A11yCanvas {
        let config = rig.config()
        config.oauth = rig.fixture.login.oauth
        config.oauth?.authorizers = [OAuthProvider.wechat: authorizer]
        let canvas = A11yCanvas(AnyView(LoginView(config: config)))
        self.canvas = canvas
        await canvas.pump(0.8)
        XCTAssertFalse(try field(.telephoneNumber, in: canvas).isFirstResponder)
        return canvas
    }
}

import ClientCore
@testable import Couli
import Login
import Router
import SwiftUI
import UIKit
import Web
import WebKit
import XCTest

/// 未勾协议的确认框。用真实 LoginRouteView 和两次 H5 容器的关闭动作跑通进出栈。
@MainActor
final class LoginAgreementReturnTests: LoginRateLimitWaitPageCase {
    private let smsPath = "/v1/auth/sms-codes"

    private func makeWeb(_ fixture: MeAppFixture) -> AppWeb {
        let directory = MeAppFixture.localDirectory(suiteName)
        let tracker = AppTracker(
            privacy: fixture.routing.privacy, update: fixture.update, network: fixture.network,
            environmentReady: { true }, credentialsReadable: { fixture.runner.credentialsReadable },
            file: ClientFile(name: "agreement-tracker.json", baseDirectory: directory),
            withdrawalRegistry: fixture.withdrawal, environmentRegistry: fixture.environmentSwitch
        )
        return AppWeb(
            config: fixture.config, network: fixture.network, routing: fixture.routing,
            privacy: fixture.routing.privacy, update: fixture.update, tracker: tracker,
            permissions: AppPermissions(file: ClientFile(name: "agreement-permissions.json", baseDirectory: directory)),
            withdrawalRegistry: fixture.withdrawal, environmentRegistry: fixture.environmentSwitch,
            auth: TrustedWebAuthDependencies(
                dataStore: .nonPersistent(), pendingFile: directory.appendingPathComponent("agreement-pending.json")
            )
        )
    }

    private func assertConfirmation(in canvas: A11yCanvas, file: StaticString = #filePath, line: UInt = #line) async {
        let ready = await canvas.wait { nodes in
            let links = nodes.filter { $0.isElement && $0.traits.contains(.link) }.map(\.id)
            return links.contains("login.confirm.agreement") && links.contains("login.confirm.privacy")
                && !nodes.contains { $0.isElement && $0.id == "login.getCode" }
        }
        XCTAssertTrue(ready, "确认框需恢复两份独立协议链接，背景不能接收焦点\(scene(canvas))", file: file, line: line)
        XCTAssertTrue(requests("POST", smsPath).isEmpty, "查看或返回不能发码", file: file, line: line)
    }

    /// 读屏已开启时直接核对系统给出的落点，不把元素重新可见当作已经移焦。
    private func assertVoiceOverFocus(_ id: String, in canvas: A11yCanvas,
                                      file: StaticString = #filePath, line: UInt = #line) async {
        guard UIAccessibility.isVoiceOverRunning else { return }
        let reached = await canvas.wait { nodes in
            let focused = UIAccessibility.focusedElement(using: .notificationVoiceOver) as? NSObject
            return nodes.contains { $0.id == id && $0.isElement && $0.object === focused }
        }
        XCTAssertTrue(reached, "VoiceOver 焦点未回到 \(id)", file: file, line: line)
    }

    private func visit(_ type: String, login: RouteDestination, router: Router, in canvas: A11yCanvas) async throws {
        try await tap("login.confirm." + type, in: canvas)
        // 包内配置没有 H5 基址。这里只验原生容器、协议类型和返回，不请求线上正文。
        let opened = await canvas.wait { nodes in
            nodes.contains { $0.isElement && $0.id == "web.trusted.close" }
                && !nodes.contains { $0.isElement && $0.id.hasPrefix("login.confirm.") }
        }
        XCTAssertTrue(opened, "\(type) 没有从确认框进入协议容器")
        let presentation = LoginPresentation(router.path)
        XCTAssertEqual(presentation.login, login)
        XCTAssertEqual(presentation.pages.map(\.route), ["Agreement"])
        XCTAssertEqual(presentation.pages.first?.params, ["type": .string(type)])
        XCTAssertTrue(requests("POST", smsPath).isEmpty)

        try await tap("web.trusted.close", in: canvas)
        await assertConfirmation(in: canvas)
        await assertVoiceOverFocus("login.confirm." + type, in: canvas)
        XCTAssertEqual(router.path, [login], "返回同一个登录实例，不重新点击获取验证码")
    }

    func testReadingBothDocumentsAndDecliningKeepsUncheckedPhoneWithoutSending() async throws {
        UserDefaultsPendingBackend().delete()
        defer { UserDefaultsPendingBackend().delete() }
        let fixture = make(account: nil)
        let router = fixture.router
        XCTAssertEqual(router.open(RouteRequest(route: RoutePolicy.login, from: .inApp)).kind, .open)
        let login = try XCTUnwrap(router.path.last)
        let web = makeWeb(fixture)
        let page = LoginRouteView(destination: login)
            .environmentObject(router)
            .environmentObject(fixture.login)
            .environmentObject(web)
        let canvas = A11yCanvas(AnyView(page))
        self.canvas = canvas
        await canvas.pump()
        try await type(Self.phoneA, in: canvas)
        XCTAssertFalse(try XCTUnwrap(node("login.agreeCheckbox", in: canvas)).traits.contains(.selected))
        try await tap("login.getCode", in: canvas)
        await assertConfirmation(in: canvas)
        for type in ["agreement", "privacy"] {
            try await visit(type, login: login, router: router, in: canvas)
        }

        let decline = fixture.login.texts.text(LoginKeys.confirmCancel)
        let cancel = try XCTUnwrap(A11yTree.element(labelled: decline, in: canvas.root))
        XCTAssertTrue(A11yTree.activate(cancel))
        let returned = await canvas.wait { nodes in
            nodes.contains { $0.isElement && $0.id == "login.getCode" && !$0.traits.contains(.notEnabled) }
                && !nodes.contains { $0.isElement && $0.id.hasPrefix("login.confirm.") }
        }
        XCTAssertTrue(returned, "拒绝后发码按钮重新可聚焦、可操作")
        await canvas.pump(0.6)
        await assertVoiceOverFocus("login.getCode", in: canvas)
        let fields = BindPhoneLayoutCanvas.all(canvas.window).compactMap { $0 as? UITextField }
        let phone = try XCTUnwrap(fields.first { $0.textContentType == .telephoneNumber })
        XCTAssertEqual(phone.text, Self.phoneA)
        XCTAssertFalse(phone.isFirstResponder, "手机号框不能抢回键盘焦点")
        XCTAssertFalse(try XCTUnwrap(node("login.agreeCheckbox", in: canvas)).traits.contains(.selected))
        XCTAssertEqual(router.path, [login])
        XCTAssertTrue(requests("POST", smsPath).isEmpty, "读完两份再拒绝，仍然零发码")
        XCTAssertTrue(requests("POST", "/v1/auth/login/sms").isEmpty)
    }

    /// 无 VoiceOver 时系统会忽略 AccessibilityFocusState 写入。沿用 A11yFocusRestoreSourceTests 的接线检查，
    /// 另由上面的操作用例验证拒绝后的实际无障碍树、输入框和请求。
    func testPhoneConfirmationRestoresAccessibilityFocusToGetCodeButton() throws {
        let root = "Packages/Features/Sources/Login/"
        let modal = try A11yAudit.source(root + "LoginView.swift").filter { !$0.isWhitespace }
        let button = try A11yAudit.source(root + "LoginView+Keyboard.swift").filter { !$0.isWhitespace }
        XCTAssertTrue(modal.contains("restoreFocusTo:model.step==.code?$codeAccessibilityFocused:$getCodeFocused"),
                      "手机号步关闭确认框时，焦点应还给发码按钮")
        XCTAssertTrue(
            button.contains(#".accessibilityFocused($getCodeFocused).accessibilityIdentifier("login.getCode")"#),
            "发码按钮与确认框的焦点还原应使用同一绑定"
        )
    }
}

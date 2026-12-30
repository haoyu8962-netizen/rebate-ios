@testable import Couli
import Login
import Me
import MeCore
import Router
import SwiftUI
import UIKit
import XCTest

/// 同一电话键盘控件还经 App 分别接到绑手机、换号第二步。两条路径都验收真实可见内容和读屏标签。
@MainActor
final class AccountPhoneEntryPageTests: App13a2TestCase {
    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    func testBindingUsesLocalNumberAndOnlyEnablesSmsWhenReady() async throws {
        script.ok("GET /v1/me", MeSamples.me(phoneBound: false))
        let app = make(phoneKnown: false)
        app.router.open(RouteRequest(route: RoutePolicy.bindPhone, from: .inApp))
        let destination = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(destination.route, RoutePolicy.bindPhone)
        let entry = app.login.bindEntry(for: destination)
        let page = BindPhoneScreen(entry: entry, texts: app.login.texts)
        let canvas = A11yCanvas(AnyView(page), width: 320)
        defer {
            canvas.close()
            withExtendedLifetime(app) {}
        }
        await canvas.pump()
        let title = app.login.texts.text(LoginKeys.phoneLabel)
        let send = try XCTUnwrap(A11yTree.node("bindPhone.getCode", in: canvas.root))
        XCTAssertTrue(send.traits.contains(.notEnabled))
        try await fillPhone("bindPhone.phone", label: title, in: canvas)
        XCTAssertTrue(entry.controller.canSendCode)
        let active = try XCTUnwrap(A11yTree.node("bindPhone.getCode", in: canvas.root))
        XCTAssertFalse(active.traits.contains(.notEnabled))
        XCTAssertTrue(bindSms.isEmpty)
    }

    func testChangeUsesLocalNumberAfterVerifyingCurrentPhone() async throws {
        let app = fixture()
        let settings = try await settings(app)
        let destination = try XCTUnwrap(app.router.path.last { $0.route == "Settings" })
        let page = NavigationStack { MeRouteView(destination: destination).environmentObject(app.me) }
        let canvas = A11yCanvas(AnyView(page))
        defer {
            canvas.close()
            withExtendedLifetime(app) {}
        }
        await canvas.pump()
        SettingsActions.make(settings, settings.state).row(try phoneRow(settings))
        let controller = try XCTUnwrap(settings.phoneChange)
        await passStep1(controller)
        XCTAssertFalse(controller.newCodeSendEnabled)
        let ready = await canvas.wait { $0.contains { $0.id == "phoneChange.newPhone" } }
        XCTAssertTrue(ready)
        let disabled = try XCTUnwrap(A11yTree.node("phoneChange.getCode", in: canvas.root))
        XCTAssertTrue(disabled.traits.contains(.notEnabled))
        try await fillPhone("phoneChange.newPhone", label: controller.texts.text("phone_change.new_label"), in: canvas)
        XCTAssertTrue(controller.newCodeSendEnabled)
        let active = try XCTUnwrap(A11yTree.node("phoneChange.getCode", in: canvas.root))
        XCTAssertFalse(active.traits.contains(.notEnabled))
        XCTAssertTrue(bindSms.isEmpty)
        XCTAssertTrue(binds.isEmpty)
    }

    private func fillPhone(_ id: String, label: String, in canvas: A11yCanvas) async throws {
        let ready = await canvas.wait { $0.contains { $0.id == id } }
        XCTAssertTrue(ready, "未找到新号输入框 \(id)")
        let element = try XCTUnwrap(A11yTree.node(id, in: canvas.root))
        XCTAssertFalse(label.isEmpty)
        XCTAssertEqual(element.label, label, "读屏不带区号")
        let fields = BindPhoneLayoutCanvas.all(canvas.window).compactMap { $0 as? UITextField }
            .filter { $0.keyboardType == .phonePad }
        XCTAssertEqual(fields.count, 1)
        let field = try XCTUnwrap(fields.first)
        XCTAssertEqual(field.textContentType, .telephoneNumber)
        _ = field.becomeFirstResponder()
        field.insertText("+86 139-0000-1234")
        await canvas.pump()
        canvas.window.endEditing(true)
        await canvas.pump()
        XCTAssertEqual(field.text, Self.newPhone, "只回显本地号码")
    }
}

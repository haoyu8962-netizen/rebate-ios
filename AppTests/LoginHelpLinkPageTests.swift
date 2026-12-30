@testable import Couli
import Login
import Router
import SwiftUI
import XCTest

/// 真实登录页上的两个求助按钮：手机号步骤「登录遇到问题」，验证码步骤「收不到验证码？」。
@MainActor
final class LoginHelpLinkPageTests: LoginRateLimitWaitPageCase {
    private typealias Rig = LoginHelpLinkRig

    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaultsPendingBackend().delete()
    }

    override func tearDown() {
        UserDefaultsPendingBackend().delete()
        super.tearDown()
    }

    private func show(_ config: LoginPageConfig) async -> A11yCanvas {
        canvas?.close()
        let shown = A11yCanvas(AnyView(LoginView(config: config)))
        canvas = shown
        await shown.pump(0.8)
        return shown
    }

    /// 两个步骤的按钮标识相同，按显示文字区分。
    private func tapHelp(_ key: String, in canvas: A11yCanvas, file: StaticString = #filePath,
                         line: UInt = #line) async throws {
        let label = LoginDraftTexts.text(key)
        func button() -> A11yNode? {
            A11yTree.elements(canvas.root).first {
                $0.id == "login.help" && $0.label == label && !$0.traits.contains(.notEnabled)
            }
        }
        let shown = await canvas.wait { _ in button() != nil }
        XCTAssertTrue(shown, "没有可用的「\(label)」\(scene(canvas))", file: file, line: line)
        let node = try XCTUnwrap(button(), file: file, line: line)
        XCTAssertTrue(A11yTree.activate(node), "「\(label)」没有接住点按", file: file, line: line)
        await canvas.pump(0.3)
    }

    func testBothHelpButtonsOpenTheConfiguredArticle() async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        try await Rig.start(fixture, script: script, links: ["login_help": Rig.target("article-phone")])
        fixture.router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let page = try XCTUnwrap(fixture.router.path.last)
        let canvas = await show(fixture.login.pageConfig(restricted: false, loginID: page.id))

        try await tapHelp(LoginKeys.help, in: canvas)
        Rig.assertHelp("article-phone", above: [page], in: fixture.router, "手机号步骤")
        fixture.router.path = [page]

        try await requestCode(Self.phoneA, in: canvas)
        try await Rig.apply(["login_help": Rig.target("article-code")], to: fixture, script: script)
        try await tapHelp(LoginKeys.codeHelp, in: canvas)
        Rig.assertHelp("article-code", above: [page], in: fixture.router, "验证码步骤")
        XCTAssertEqual(requests("POST", "/v1/auth/sms-codes").count, 1, "看帮助不能重新发码")
    }

    /// 受限登录不显示求助入口（BR-ID-01 细则「受限会话」），配置了文章也一样。
    func testRestrictedLoginStillHidesHelp() async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        try await Rig.start(fixture, script: script, links: ["login_help": Rig.target("article-1")])
        fixture.routing.on10405(minSupported: "99.0.0")
        fixture.router.openFromForceUpdatePage(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let page = try XCTUnwrap(fixture.router.path.last)
        XCTAssertTrue(page.fromForceUpdatePage)
        let canvas = await show(fixture.login.pageConfig(restricted: true, loginID: page.id))

        let ready = await canvas.wait { nodes in nodes.contains { $0.id == "login.getCode" } }
        XCTAssertTrue(ready, "前提：受限登录页已显示\(scene(canvas))")
        XCTAssertNil(node("login.help", in: canvas), "受限登录页不能出现求助入口\(scene(canvas))")
    }
}

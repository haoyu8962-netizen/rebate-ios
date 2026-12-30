@testable import Couli
import Foundation
import Login
import Router
import SwiftUI
import XCTest

/// 登录页求助入口的两处边界：服务端整块撤掉 `help_links`；同一回调在帮助页已打开后又被调用。
@MainActor
final class LoginHelpLinkEdgeTests: LoginRateLimitWaitPageCase {
    private typealias Rig = LoginHelpLinkRig

    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaultsPendingBackend().delete()
    }

    override func tearDown() {
        UserDefaultsPendingBackend().delete()
        super.tearDown()
    }

    private func openLogin(_ fixture: MeAppFixture) throws -> (page: RouteDestination, config: LoginPageConfig) {
        fixture.router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let page = try XCTUnwrap(fixture.router.path.last)
        XCTAssertEqual(page.route, RoutePolicy.login, "前提：登录页已打开")
        return (page, fixture.login.pageConfig(restricted: false, loginID: page.id))
    }

    /// 走登录模态的系统返回，只退掉上面的一页。
    private func goBack(_ router: Router, file: StaticString = #filePath, line: UInt = #line) throws {
        let presentation = LoginPresentation(router.path)
        router.path = try XCTUnwrap(
            presentation.returning(to: presentation.pages.dropLast().map(\.id), current: router.path),
            "登录页上面没有可以返回的页面", file: file, line: line
        )
    }

    // MARK: - 整块撤掉 help_links

    /// 契约里 `help_links` 不是必填，200 可以整块不带。这份 200 就是当前配置，上一份里的文章已经撤下。
    /// 03 §4.3 只给 `features.search_status` 与 `link_patterns` 定了向旧配置回落，没有 `help_links`；
    /// BR-TEXT-14 表 C `login.help_entry`：未配置时打开帮助中心首页。
    func testOmittedHelpLinksDoNotReviveTheWithdrawnArticle() async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        try await Rig.start(fixture, script: script, links: ["login_help": Rig.target("article-withdrawn")])
        let (page, config) = try openLogin(fixture)
        config.onHelp()
        Rig.assertHelp("article-withdrawn", above: [page], in: fixture.router, "前提：第一份 200 有文章")
        try goBack(fixture.router)

        var next = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(Rig.config(links: [:]).utf8)) as? [String: Any]
        )
        next.removeValue(forKey: "help_links")
        script.ok("GET /v1/config", MeSamples.json(next))
        let issued = fixture.config.store.issuedFetchId
        fixture.config.requestFresh()
        await waitUntil("第二份 200 没有生效") { fixture.config.store.appliedFetchId > issued }
        XCTAssertFalse(fixture.config.snapshotJson.contains("help_links"), "前提：当前配置整块没有这个键")
        XCTAssertEqual(fixture.config.source, "current", "前提：生效的是第二份 200")

        config.onHelp()
        Rig.assertHelp(nil, above: [page], in: fixture.router, "整块撤掉之后")
    }

    /// 对照：拉取失败不是撤下。本次运行里继续用当前配置，重启后用上次成功的整份配置（03 §4.3）。
    func testFailedRefreshStillOpensTheLastConfirmedArticle() async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        try await Rig.start(fixture, script: script, links: ["login_help": Rig.target("article-kept")])
        addTeardownBlock { @MainActor in try? fixture.config.cleaner.cleanForEnvironmentSwitch() }
        script.on("GET /v1/config", .disconnect)
        let confirmed = fixture.config.store.appliedFetchId
        let sent = requests("GET", "/v1/config").count
        fixture.config.requestFresh()
        await waitUntil("没有重新拉取") { self.requests("GET", "/v1/config").count > sent }
        await settle()
        XCTAssertEqual(fixture.config.store.appliedFetchId, confirmed, "前提：这次拉取失败")
        let (page, config) = try openLogin(fixture)
        config.onHelp()
        Rig.assertHelp("article-kept", above: [page], in: fixture.router, "拉取失败")

        // 同一套本机文件重新启动，服务端仍连不上。
        let restarted = make(account: nil)
        defer { withExtendedLifetime(restarted) {} }
        restarted.login.agentConfig = restarted.config
        restarted.config.startIfSettled(.settled)
        XCTAssertEqual(restarted.config.source, "lkg", "前提：重启后读到上次成功的配置")
        let again = try openLogin(restarted)
        again.config.onHelp()
        Rig.assertHelp("article-kept", above: [again.page], in: restarted.router, "重启且拉取失败")
    }

    // MARK: - 登录页在栈里但已被盖住

    /// 手机号步骤的真实按钮：转场还没盖住它时连点两下。
    func testDoubleTapOnTheHelpButtonOpensOneHelpPage() async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        try await Rig.start(fixture, script: script, links: ["login_help": Rig.target("article-1")])
        let (page, config) = try openLogin(fixture)
        let shown = A11yCanvas(AnyView(LoginView(config: config)))
        canvas = shown
        let ready = await shown.wait { nodes in
            nodes.contains { $0.id == "login.help" && $0.isElement && !$0.traits.contains(.notEnabled) }
        }
        XCTAssertTrue(ready, "前提：求助按钮可点\(scene(shown))")
        let button = try XCTUnwrap(node("login.help", in: shown))

        XCTAssertTrue(A11yTree.activate(button), "第一下应接住")
        XCTAssertEqual(fixture.router.path.map(\.route), [RoutePolicy.login, Rig.help], "前提：第一下已打开帮助")
        _ = A11yTree.activate(button)
        await shown.pump(0.3)

        Rig.assertHelp("article-1", above: [page], in: fixture.router, "连点两下")
    }

    func testRepeatedHelpCallbackAddsNothingUntilLoginIsOnTopAgain() async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        try await Rig.start(fixture, script: script, links: ["login_help": Rig.target("article-1")])
        let router = fixture.router
        let (page, config) = try openLogin(fixture)

        config.onHelp()
        Rig.assertHelp("article-1", above: [page], in: router, "第一次")
        let opened = router.path
        config.onHelp()
        XCTAssertEqual(router.path, opened, "帮助页已盖住登录页，第二次不能再压一个")

        router.path = [page]
        config.onHelp()
        Rig.assertHelp("article-1", above: [page], in: router, "返回登录页后仍能再打开")
    }

    func testHelpCallbackIsIgnoredWhileAnAgreementCoversLogin() async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        try await Rig.start(fixture, script: script, links: ["login_help": Rig.target("article-1")])
        let router = fixture.router
        let (page, config) = try openLogin(fixture)
        config.onAgreement("privacy")
        XCTAssertEqual(router.path.map(\.route), [RoutePolicy.login, "Agreement"], "前提：协议盖住登录页")
        let covered = router.path

        config.onHelp()
        XCTAssertEqual(router.path, covered, "登录页被协议盖住，迟到的求助点击不能再压页面")

        router.path = [page]
        config.onHelp()
        Rig.assertHelp("article-1", above: [page], in: router, "从协议返回后")
    }
}

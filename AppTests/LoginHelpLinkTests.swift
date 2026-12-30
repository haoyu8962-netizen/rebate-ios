@testable import Couli
import Login
import Router
import XCTest

/// 登录页求助入口：打开 `help_links.login_help` 指定的帮助文章；没有配置或配置不合契约时打开帮助中心首页。
@MainActor
final class LoginHelpLinkTests: MeTestCase {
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
        XCTAssertEqual(page.route, RoutePolicy.login)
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

    // MARK: - 指定文章

    func testConfiguredArticleOpensAndReturnsToTheSameLogin() async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        // 同时配了别的键，不能拿错。
        try await Rig.start(fixture, script: script, links: [
            "login_help": Rig.target("article-login"), "price_compare": Rig.target("article-price"),
            "withdraw_rules": Rig.target("article-withdraw"),
        ])
        let router = fixture.router
        XCTAssertEqual(router.open(RouteRequest(route: "Ledger", from: .inApp)).kind, .requireLogin)
        let page = try XCTUnwrap(router.path.last)
        let config = fixture.login.pageConfig(restricted: false, loginID: page.id)

        config.onHelp()

        Rig.assertHelp("article-login", above: [page], in: router, "已配置文章")
        XCTAssertEqual(router.path.last?.fromForceUpdatePage, false)
        XCTAssertEqual(router.pendingRouteName, "Ledger", "看帮助不能丢掉登录后的去处")

        try goBack(router)
        XCTAssertEqual(router.path, [page], "返回到原来的登录页实例")
        XCTAssertTrue(config.isCurrent())

        config.onAgreement("privacy")
        XCTAssertEqual(router.path.map(\.route), [RoutePolicy.login, "Agreement"])
        XCTAssertEqual(router.path.last?.params, ["type": .string("privacy")])
        try goBack(router)
        XCTAssertEqual(router.path, [page], "协议也返回到原来的登录页实例")

        config.onHelp()
        Rig.assertHelp("article-login", above: [page], in: router, "从协议返回后再点")
        try goBack(router)
        config.onClose()
        XCTAssertTrue(router.path.isEmpty, "登录页仍能正常关闭")
    }

    // MARK: - 没有配置

    func testWithoutConfigurationOpensHelpHome() async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        let (page, config) = try openLogin(fixture)

        XCTAssertNil(fixture.login.agentConfig, "前提：还没有接配置")
        config.onHelp()
        Rig.assertHelp(nil, above: [page], in: fixture.router, "没有接配置")
        try goBack(fixture.router)

        fixture.login.agentConfig = fixture.config
        XCTAssertEqual(fixture.config.store.appliedFetchId, 0, "前提：还没有拉到配置")
        config.onHelp()
        Rig.assertHelp(nil, above: [page], in: fixture.router, "只有包内配置")
        try goBack(fixture.router)

        try await Rig.start(fixture, script: script, links: ["price_compare": Rig.target("article-price")])
        config.onHelp()
        Rig.assertHelp(nil, above: [page], in: fixture.router, "只配了别的帮助文章")
    }

    // MARK: - 配置变化

    private struct ConfigStep {
        let name: String
        let links: [String: Any]
        let article: String?
    }

    /// 同一个已经打开的登录页、同一份回调，每次点按都读此刻生效的配置。
    func testOpenLoginFollowsConfigurationChangesImmediately() async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        try await Rig.start(fixture, script: script, links: [:])
        let (page, config) = try openLogin(fixture)
        let steps = [
            ConfigStep(name: "新增", links: ["login_help": Rig.target("article-1")], article: "article-1"),
            ConfigStep(name: "换文章", links: ["login_help": Rig.target("article-2")], article: "article-2"),
            ConfigStep(name: "清空", links: [:], article: nil),
            ConfigStep(name: "重新配置", links: ["login_help": Rig.target("article-1")], article: "article-1"),
            ConfigStep(name: "只删这个键", links: ["price_compare": Rig.target("article-price")], article: nil),
        ]
        config.onHelp()
        Rig.assertHelp(nil, above: [page], in: fixture.router, "起初没有配置")
        try goBack(fixture.router)
        for step in steps {
            try await Rig.apply(step.links, to: fixture, script: script)
            XCTAssertEqual(fixture.router.path, [page], "\(step.name)：配置到达本身不能导航")
            config.onHelp()
            Rig.assertHelp(step.article, above: [page], in: fixture.router, step.name)
            try goBack(fixture.router)
        }
    }

    /// 切换环境清掉配置后，不能再打开旧环境的文章。
    func testClearedEnvironmentConfigurationFallsBackToHome() async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        try await Rig.start(fixture, script: script, links: ["login_help": Rig.target("article-old-env")])
        let (page, config) = try openLogin(fixture)
        config.onHelp()
        Rig.assertHelp("article-old-env", above: [page], in: fixture.router, "切换前")
        try goBack(fixture.router)

        try fixture.config.cleaner.cleanForEnvironmentSwitch()

        config.onHelp()
        Rig.assertHelp(nil, above: [page], in: fixture.router, "切换后")
    }

    // MARK: - 不合契约的配置

    /// HelpLinkTarget：route 只能是 Help，params 只能有一个非空字符串 article_id。
    /// 每一项之前都先让一份有效配置生效，这样误用上一份配置里的文章也会被发现。
    private func checkFallsBack(_ cases: [(name: String, value: Any)]) async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        let valid = ["login_help": Rig.target("article-valid")]
        try await Rig.start(fixture, script: script, links: valid)
        let (page, config) = try openLogin(fixture)
        for item in cases {
            try await Rig.apply(valid, to: fixture, script: script)
            config.onHelp()
            Rig.assertHelp("article-valid", above: [page], in: fixture.router, "\(item.name) 之前的有效配置")
            try goBack(fixture.router)

            try await Rig.apply(["login_help": item.value], to: fixture, script: script)
            config.onHelp()
            Rig.assertHelp(nil, above: [page], in: fixture.router, item.name)
            XCTAssertNil(fixture.router.pendingRouteName, "\(item.name)：不能登记别的去处")
            XCTAssertFalse(fixture.router.consentRequested, item.name)
            // 失败时也回到同一起点，后面的项不受影响。
            fixture.router.path = [page]
        }
    }

    func testInvalidEntryOrRouteFallsBackToHome() async throws {
        let params = ["article_id": "article-bad"]
        try await checkFallsBack([
            ("整项为 null", NSNull()),
            ("整项是字符串", "article-bad"),
            ("整项是数组", [Rig.target("article-bad")]),
            ("缺 route", ["params": params]),
            ("route 为 null", ["route": NSNull(), "params": params]),
            ("route 不是字符串", ["route": 1, "params": params]),
            ("route 为空", ["route": "", "params": params]),
            ("route 大小写不符", ["route": "help", "params": params]),
            ("未知路由", ["route": "NoSuchRoute", "params": params]),
            ("免登录的别的页面", ["route": "Settings", "params": [String: String]()]),
            ("协议页", ["route": "Agreement", "params": ["type": "privacy"]]),
            ("资金页", ["route": "Withdraw", "params": [String: String]()]),
            ("外部网页", ["route": "ExternalPage", "params": ["url": "https://example.test/"]]),
        ])
    }

    func testInvalidParamsFallBackToHome() async throws {
        try await checkFallsBack([
            ("缺 params", ["route": Rig.help]),
            ("params 为 null", ["route": Rig.help, "params": NSNull()]),
            ("params 不是对象", ["route": Rig.help, "params": ["article-bad"]]),
            ("params 为空对象", ["route": Rig.help, "params": [String: String]()]),
            ("article_id 为空", Rig.target("")),
            ("article_id 为 null", ["route": Rig.help, "params": ["article_id": NSNull()]]),
            ("article_id 是数字", ["route": Rig.help, "params": ["article_id": 12]]),
            ("article_id 是布尔值", ["route": Rig.help, "params": ["article_id": true]]),
            ("多一个字符串参数", [
                "route": Rig.help, "params": ["article_id": "article-bad", "url": "https://example.test/"],
            ]),
            // 只留字符串参数的写法会悄悄丢掉它，把坏配置当成好的。
            ("多一个非字符串参数", ["route": Rig.help, "params": ["article_id": "article-bad", "extra": 1]]),
        ])
    }

    // MARK: - 旧页面

    func testClosedLoginCallbackIsIgnoredEvenAfterAnotherLoginOpens() async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        try await Rig.start(fixture, script: script, links: ["login_help": Rig.target("article-1")])
        let router = fixture.router
        let old = try openLogin(fixture)
        old.config.onClose()
        XCTAssertTrue(router.path.isEmpty)

        old.config.onHelp()
        XCTAssertTrue(router.path.isEmpty, "登录页已关闭，迟到的点按不能再打开帮助")

        let current = try openLogin(fixture)
        XCTAssertNotEqual(current.page.id, old.page.id)
        try await Rig.apply(["login_help": Rig.target("article-2")], to: fixture, script: script)
        old.config.onHelp()
        XCTAssertEqual(router.path, [current.page], "旧登录页的点按不能作用到新登录页上")

        current.config.onHelp()
        Rig.assertHelp("article-2", above: [current.page], in: router, "新登录页")
    }

    // MARK: - 受限访问

    /// 低于最低版本：帮助中心不在强更页可进的页面里，配置了文章也不能借它绕过。
    func testForceUpdateKeepsHelpOutOfReach() async throws {
        let fixture = make(account: nil)
        defer { withExtendedLifetime(fixture) {} }
        try await Rig.start(fixture, script: script, links: ["login_help": Rig.target("article-1")])
        let router = fixture.router
        let ordinary = try openLogin(fixture)
        fixture.routing.on10405(minSupported: "99.0.0")
        let blocked = router.path
        XCTAssertEqual(blocked.map(\.route), [RoutePolicy.forceUpdate], "前提：进入强更页")

        ordinary.config.onHelp()
        XCTAssertEqual(router.path, blocked, "强更前打开的登录页不能再打开帮助")

        router.openFromForceUpdatePage(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let page = try XCTUnwrap(router.path.last)
        XCTAssertEqual(page.route, RoutePolicy.login)
        XCTAssertTrue(page.fromForceUpdatePage)
        let restricted = fixture.login.pageConfig(restricted: true, loginID: page.id)
        XCTAssertTrue(restricted.isCurrent())

        restricted.onHelp()
        XCTAssertEqual(router.path, blocked + [page], "受限登录不能打开帮助文章或帮助首页")
        try await Rig.apply([:], to: fixture, script: script)
        restricted.onHelp()
        XCTAssertEqual(router.path, blocked + [page], "没有配置时的回退同样不能越过强更")

        restricted.onAgreement("privacy")
        XCTAssertEqual(router.path.map(\.route), [RoutePolicy.forceUpdate, RoutePolicy.login, "Agreement"])
        XCTAssertEqual(router.path.last?.fromForceUpdatePage, true, "受限登录里的协议照常可读")
        try goBack(router)
        XCTAssertEqual(router.path, blocked + [page])
    }
}

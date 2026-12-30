import Combine
@testable import Couli
import DesignSystem
import Login
import Router
import XCTest

/// 会话失效时登录页可能已经打开，上面还盖着帮助或协议。复用同一个登录实例时，页面不会重新读取入场配置，
/// 所以提示必须当场投递，也不能留给下一次登录。本文件只用现有接口，不依赖 LoginOverlayScope。
@MainActor
final class LoginSessionExpiredReuseTests: MeTestCase {
    private var notices: [CouliToastMessage] = []
    private var watch: AnyCancellable?

    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaultsPendingBackend().delete()
    }

    override func tearDown() {
        UserDefaultsPendingBackend().delete()
        super.tearDown()
    }

    private var expiredText: String {
        LoginDraftTexts.text(LoginKeys.sessionExpired)
    }

    private func observe(_ login: AppLogin) {
        notices = []
        watch = login.$toast.compactMap(\.self).sink { [unowned self] message in
            MainActor.assumeIsolated { notices.append(message) }
        }
    }

    private func checkReuse(below document: RouteRequest) throws {
        let fixture = make(account: nil)
        let router = fixture.router
        router.open(RouteRequest(route: "Settings", from: .inApp))
        let origin = try XCTUnwrap(router.path.last)
        router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let page = try XCTUnwrap(router.path.last)
        let shown = fixture.login.pageConfig(restricted: false, loginID: page.id)
        XCTAssertFalse(shown.sessionExpired, "前提：普通登录没有失效提示")
        router.open(document)
        XCTAssertEqual(router.path.map(\.route), ["Settings", RoutePolicy.login, document.route], "前提：上方有关联页面")
        observe(fixture.login)

        fixture.login.openSessionExpiredLogin()

        XCTAssertEqual(router.path, [origin, page], "收起关联页面，复用同一个登录实例")
        XCTAssertEqual(notices.map(\.text), [expiredText], "已打开的登录页要当场收到一次提示")
        XCTAssertEqual(fixture.login.toast, notices.last)
        XCTAssertFalse(
            fixture.login.pageConfig(restricted: false, loginID: page.id).sessionExpired,
            "重绘取配置时不能再投递一次"
        )

        router.removeRoute(RoutePolicy.login)
        router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let next = try XCTUnwrap(router.path.last)
        XCTAssertNotEqual(next.id, page.id)
        XCTAssertFalse(
            fixture.login.pageConfig(restricted: false, loginID: next.id).sessionExpired,
            "下一次普通登录不能带上旧的失效提示"
        )
        XCTAssertEqual(notices.count, 1)
    }

    func testExpiryBelowHelpReusesLoginAndDeliversOnce() throws {
        try checkReuse(below: RouteRequest(route: "Help", from: .inApp))
    }

    func testExpiryBelowAgreementReusesLoginAndDeliversOnce() throws {
        try checkReuse(below: RouteRequest(route: "Agreement", values: ["type": .string("privacy")], from: .inApp))
    }

    /// 对照：登录已在栈顶时，每次失效各投递一次，实例不变。
    func testExpiryOnTopLoginDeliversOncePerRequest() throws {
        let fixture = make(account: nil)
        fixture.router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let page = try XCTUnwrap(fixture.router.path.last)
        observe(fixture.login)

        fixture.login.openSessionExpiredLogin()
        fixture.login.openSessionExpiredLogin()

        XCTAssertEqual(fixture.router.path, [page])
        XCTAssertEqual(notices.map(\.text), [expiredText, expiredText])
        XCTAssertTrue(notices.allSatisfy { $0.icon != .success })
        XCTAssertEqual(Set(notices.map(\.id)).count, 2, "两次失效是两次请求")
        XCTAssertFalse(fixture.login.pageConfig(restricted: false, loginID: page.id).sessionExpired)
    }

    /// 对照：新开的登录页由入场配置投递，且只投递一次，不再叠一条应用级提示。
    func testExpiryOpeningNewLoginDeliversThroughFirstConfigOnly() throws {
        let fixture = make(account: nil)
        observe(fixture.login)

        fixture.login.openSessionExpiredLogin()

        let page = try XCTUnwrap(fixture.router.path.last)
        XCTAssertEqual(fixture.router.path.map(\.route), [RoutePolicy.login])
        let config = fixture.login.pageConfig(restricted: false, loginID: page.id)
        XCTAssertTrue(config.sessionExpired)
        let model = LoginViewModel(config: config)
        model.appeared()
        XCTAssertNotEqual(try XCTUnwrap(model.toast).icon, .success)
        model.disappeared()
        XCTAssertFalse(fixture.login.pageConfig(restricted: false, loginID: page.id).sessionExpired)
        XCTAssertTrue(notices.isEmpty, "入场提示和应用级提示不能重复")
    }

    /// 对照：强更拦下普通登录时，受限登录和协议不动，也不留下提示标记。
    func testRemovingMemberContentAfterExpiryKeepsTheNewLogin() throws {
        let fixture = make()
        let router = fixture.router
        let settings = RouteDestination(route: "Settings")
        router.path = [settings, RouteDestination(route: "RiskNotice"), RouteDestination(route: "Appeal")]
        XCTAssertTrue(fixture.me.currentIdentity.member)
        fixture.client.signOut()
        fixture.login.openSessionExpiredLogin()
        let login = try XCTUnwrap(router.path.last)
        XCTAssertEqual(login.route, RoutePolicy.login)

        fixture.me.syncIdentity()
        XCTAssertEqual(router.path, [settings, login], "只移除过期的会员内容，不能把刚打开的登录页也关掉")
        XCTAssertTrue(fixture.login.pageConfig(restricted: false, loginID: login.id).sessionExpired)
        router.close(login)
        XCTAssertEqual(router.path, [settings], "关闭登录后不能回到过期的账号内容")
    }

    func testSessionChangeAlsoClosesPreviousCustomerService() throws {
        let fixture = make()
        fixture.me.cs.open(from: "Settings")
        XCTAssertNotNil(fixture.me.cs.sheet, "本地没有客服地址，显示帮助半屏")
        try fixture.switchAccount(to: "user-b")
        fixture.me.syncIdentity()
        XCTAssertNil(fixture.me.cs.sheet, "换账号后不应保留旧客服状态")
    }

    func testBlockedExpiryKeepsRestrictedPagesAndLeavesNoPendingNotice() throws {
        let fixture = make(account: nil)
        let router = fixture.router
        fixture.routing.on10405(minSupported: "99.0.0")
        router.openFromForceUpdatePage(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let page = try XCTUnwrap(router.path.last)
        router.openFromForceUpdatePage(
            RouteRequest(route: "Agreement", values: ["type": .string("privacy")], from: .inApp)
        )
        let before = router.path
        XCTAssertEqual(before.map(\.route), [RoutePolicy.forceUpdate, RoutePolicy.login, "Agreement"])

        fixture.login.openSessionExpiredLogin()

        XCTAssertEqual(router.path, before)
        XCTAssertFalse(fixture.login.pageConfig(restricted: true, loginID: page.id).sessionExpired)
    }
}

import Combine
@testable import Couli
import Router
import XCTest

/// 从真实入口守卫走到登录模态，检查原始路由和给 NavigationStack 的关联页面。
@MainActor
final class LoginNativeStackTests: XCTestCase {
    private let pending = PendingActionStore(backend: MemoryPendingBackend())
    private var pathWatch: AnyCancellable?
    private var state = GuardState(
        privacyState: .consented, updateState: .ok, sessionState: .guest, environmentSettled: true,
        appVersion: AppRouting.appVersion, isDebugBuild: AppRouting.isDebugBuild
    )

    private func makeRouter() -> Router {
        let router = Router(routes: AppRouting.routeTable, pendingStore: pending) { [unowned self] in state }
        // 先追加再修剪也会把递归路径发布给视图，不能只检查 open 返回时的终态。
        pathWatch = router.$path.sink { path in
            XCTAssertLessThanOrEqual(path.filter { $0.route == RoutePolicy.login }.count, 1)
            XCTAssertFalse(LoginPresentation(path).pages.contains { $0.route == RoutePolicy.login },
                           "关联页面不能再渲染 LoginRouteView")
        }
        return router
    }

    private func assertLogin(_ login: RouteDestination, above base: [RouteDestination], in router: Router,
                             file: StaticString = #filePath, line: UInt = #line) {
        let presentation = LoginPresentation(router.path)
        XCTAssertEqual(router.path.filter { $0.route == RoutePolicy.login }, [login],
                       "重复请求应复用同一个登录实例", file: file, line: line)
        XCTAssertEqual(presentation.base, base, file: file, line: line)
        XCTAssertEqual(presentation.login, login, file: file, line: line)
        XCTAssertEqual(router.path.last, login, "需要登录时应回到原来的登录表单", file: file, line: line)
    }

    func testHelpOrdersThenHelpLedgerReusesLoginAndResumesOnlyLatestValidRequest() throws {
        let router = makeRouter()
        XCTAssertEqual(router.open(RouteRequest(route: "Settings", from: .inApp)).kind, .open)
        let origin = try XCTUnwrap(router.path.last)
        XCTAssertEqual(router.open(RouteRequest(route: RoutePolicy.login, from: .inApp)).kind, .open)
        let login = try XCTUnwrap(router.path.last)
        XCTAssertFalse(login.fromForceUpdatePage)

        // Help 是 H5，页面内导航走 bridge。第二次点击要替换待办，即使登录页已经打开。
        for route in ["OrderList", "Ledger"] {
            XCTAssertEqual(router.open(RouteRequest(route: "Help", from: .inApp)).kind, .open)
            XCTAssertEqual(LoginPresentation(router.path).pages.map(\.route), ["Help"])
            let decision = router.open(RouteRequest(route: route, from: .bridge))
            XCTAssertEqual(decision.kind, .requireLogin, route)
            XCTAssertEqual(decision.route, RoutePolicy.login)
            assertLogin(login, above: [origin], in: router)
            XCTAssertEqual(router.pendingRouteName, route)
            XCTAssertEqual(pending.load(now: pending.now)?.origin, RouteSource.bridge.rawValue)
        }

        let saved = try XCTUnwrap(pending.load(now: pending.now))
        let invalid = router.open(RouteRequest(route: "OrderDetail", from: .bridge))
        XCTAssertEqual(invalid.kind, .reject, "缺少 order_id")
        XCTAssertEqual(invalid.reason, GuardReason.paramsInvalid)
        XCTAssertEqual(pending.load(now: pending.now), saved, "非法请求不能覆盖流水待办")
        XCTAssertEqual(router.open(RouteRequest(route: "Withdraw", from: .inApp)).kind, .requireLogin)
        XCTAssertEqual(pending.load(now: pending.now), saved, "需二次验证的操作不登记")
        assertLogin(login, above: [origin], in: router)

        state.session = .phoneBound
        router.removeRoute(RoutePolicy.login)
        router.prerequisiteCompleted()
        XCTAssertEqual(router.path.map(\.route), ["Settings", "Ledger"])
        XCTAssertEqual(router.path.first, origin)
        XCTAssertEqual(router.tabRoot.route, RoutePolicy.home, "旧的订单入口不再执行")
        XCTAssertFalse(router.hasPendingAction)
        let resumed = router.path
        router.resumePending()
        XCTAssertEqual(router.path, resumed, "同一条待办只恢复一次")
    }

    func testExplicitLoginFromHelpAndPendingRetryPreserveOrderAndLoginIdentity() throws {
        let router = makeRouter()
        let values: [String: JSONValue] = ["order_id": .string("order-r4")]
        XCTAssertEqual(
            router.open(RouteRequest(route: "OrderDetail", values: values, from: .inApp)).kind,
            .requireLogin
        )
        let login = try XCTUnwrap(router.path.last)
        let saved = try XCTUnwrap(pending.load(now: pending.now))
        XCTAssertEqual(router.open(RouteRequest(route: "Help", from: .inApp)).kind, .open)
        let help = LoginPresentation(router.path)
        XCTAssertEqual(help.pages.map(\.route), ["Help"])

        XCTAssertEqual(router.open(RouteRequest(route: RoutePolicy.login, from: .bridge)).kind, .open)
        assertLogin(login, above: [], in: router)
        XCTAssertNil(help.returning(to: [], current: router.path), "旧 Help 的返回回调已失效")
        router.resumePending()
        assertLogin(login, above: [], in: router)
        XCTAssertEqual(pending.load(now: pending.now), saved)

        state.session = .phoneBound
        router.removeRoute(RoutePolicy.login)
        router.prerequisiteCompleted()
        XCTAssertEqual(router.path.map(\.route), ["OrderDetail"])
        XCTAssertEqual(router.path.last?.params, values)
        XCTAssertFalse(router.hasPendingAction)
    }

    func testForcedUpdateReplacesOrdinaryLoginAndKeepsRestrictedLoginSeparate() throws {
        let router = makeRouter()
        router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let ordinary = try XCTUnwrap(router.path.last)
        router.open(RouteRequest(route: "Help", from: .inApp))
        state.update = .belowMin
        XCTAssertEqual(router.open(RouteRequest(route: "Ledger", from: .bridge)).kind, .forceUpdate)
        XCTAssertEqual(router.path.map(\.route), [RoutePolicy.forceUpdate])
        let force = try XCTUnwrap(router.path.first)

        let request = RouteRequest(route: RoutePolicy.login, from: .inApp)
        XCTAssertEqual(router.openFromForceUpdatePage(request).kind, .open)
        let restricted = try XCTUnwrap(router.path.last)
        XCTAssertNotEqual(restricted.id, ordinary.id)
        XCTAssertTrue(restricted.fromForceUpdatePage)
        let agreement = RouteRequest(route: "Agreement", values: ["type": .string("privacy")], from: .inApp)
        XCTAssertEqual(router.openFromForceUpdatePage(agreement).kind, .open)
        let linked = try XCTUnwrap(router.path.last)
        XCTAssertTrue(linked.fromForceUpdatePage)
        XCTAssertEqual(LoginPresentation(router.path).pages, [linked])

        let before = router.path
        for route in ["OrderList", "Ledger", RoutePolicy.login] {
            XCTAssertEqual(router.open(RouteRequest(route: route, from: .bridge)).kind, .forceUpdate)
            XCTAssertEqual(router.path, before, "普通来源不能进入受限登录或打断阅读")
            XCTAssertFalse(router.hasPendingAction)
        }
        XCTAssertEqual(router.openFromForceUpdatePage(request).kind, .open)
        assertLogin(restricted, above: [force], in: router)
        XCTAssertFalse(router.hasPendingAction)
        router.presentedLogin.wrappedValue = nil
        XCTAssertEqual(router.path, [force])
    }
}

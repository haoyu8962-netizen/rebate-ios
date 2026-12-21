import Foundation
import Generated
import XCTest
@testable import Router

/// 负责人 2026-12-18：不做「找回订单」。契约 routes.json 仍登记 FindOrder（待契约仓库删除），所以旧版首页配置、推送、深链、
/// JSBridge nav.open 和已登记的 pending_action 都可能还带着它；Router 一律改落 Help（参数丢弃、来源不变），守卫、pending_action
/// 登记与执行都按 Help 走，任何情况下都不打开 FindOrder、也不登记 FindOrder 的 pending_action。
@MainActor
final class RouterRetiredRouteTests: XCTestCase {
    private var guardState = GuardState(
        privacyState: .consented,
        updateState: .ok,
        sessionState: .guest,
        environmentSettled: true,
        appVersion: "1.0.0",
        isDebugBuild: false
    )
    private var now: Int64 = 1_000_000
    private let legacyParams: [String: JSONValue] = [
        "order_no": .string("3712345678901234567"), "platform": .string("taobao"),
    ]

    private func makeRouter(backend: MemoryPendingBackend = MemoryPendingBackend()) -> Router {
        let store = PendingActionStore(backend: backend, clock: { [unowned self] in now })
        return Router(pendingStore: store, state: { [unowned self] in guardState })
    }

    private func assertLandedOnHelp(
        _ router: Router, _ label: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(router.path.map(\.route), ["Help"], "\(label)：落到 Help", file: file, line: line)
        XCTAssertEqual(router.path.last?.params, [:], "\(label)：参数丢弃", file: file, line: line)
        XCTAssertEqual(router.lastDecision?.route, "Help", "\(label)：守卫按 Help 判", file: file, line: line)
        XCTAssertFalse(
            router.path.contains { $0.route == "FindOrder" }, "\(label)：不打开 FindOrder", file: file, line: line
        )
    }

    private func assertNoFindOrderPending(_ backend: MemoryPendingBackend, _ label: String,
                                          file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(backend.read()?.contains("FindOrder") == true, "\(label)：不登记 FindOrder 的 pending_action",
                       file: file, line: line)
    }

    func testRetiredTableMapsFindOrderToHelp() {
        XCTAssertEqual(RoutePolicy.retiredRoutes, ["FindOrder": "Help"])
        XCTAssertNotNil(Routes.all["FindOrder"], "前提：契约仍登记 FindOrder")
        for (old, new) in RoutePolicy.retiredRoutes {
            XCTAssertNotNil(Routes.all[new], "\(old) 的新落点 \(new) 在路由表里")
            XCTAssertNil(RoutePolicy.retiredRoutes[new], "\(old) 的新落点 \(new) 自己没有停用（不连环改落）")
        }
    }

    /// App 内、深链、推送、JSBridge、pending_action 来源：游客与已登录都落到无参 Help。
    func testEverySourceWithParamsLandsOnHelpWithoutParams() {
        let sources: [RouteSource] = [.inApp, .deeplink, .push, .bridge, .pendingAction]
        for session in [SessionState.guest, .loggedIn, .phoneBound] {
            guardState.session = session
            for source in sources {
                let backend = MemoryPendingBackend()
                let router = makeRouter(backend: backend)
                let decision = router.open(RouteRequest(route: "FindOrder", values: legacyParams, from: source))
                let label = "\(session) \(source.rawValue)"
                XCTAssertTrue(decision.opensPage, "\(label)：Help 不需要登录，直接打开")
                assertLandedOnHelp(router, label)
                XCTAssertNil(backend.read(), "\(label)：Help 直接打开，不登记任何 pending_action")
            }
        }
    }

    /// 改落之前 FindOrder 要登录：游客从 App 内点它会先进登录页并登记 FindOrder。改落后不进登录页、不登记。
    func testGuestIsNotSentToLoginAndNothingIsRemembered() {
        let backend = MemoryPendingBackend()
        let router = makeRouter(backend: backend)
        router.open(RouteRequest(route: "FindOrder", from: .inApp))
        assertLandedOnHelp(router, "游客 App 内")
        XCTAssertFalse(router.path.contains { $0.route == RoutePolicy.login }, "不进登录页")
        XCTAssertNil(backend.read())
    }

    /// 来源不变：深链按深链入口校验（Help 声明了 deeplink，所以能打开；FindOrder 本身没有声明 deeplink）。
    func testDeepLinkParsedFindOrderLandsOnHelp() throws {
        XCTAssertFalse(Routes.all["FindOrder"]?.entries.contains(.deeplink) == true, "前提：FindOrder 不声明 deeplink")
        let config = DeepLinkConfig(schemes: ["couli-test"], hosts: ["l.example.invalid"])
        let request = try XCTUnwrap(DeepLinkParser.parse(url: "couli-test://r/FindOrder", config: config))
        XCTAssertEqual(request.sourceKind, .deeplink)
        let router = makeRouter()
        router.open(request)
        assertLandedOnHelp(router, "深链")
    }

    /// 环境未就绪时深链排队：排进启动队列的是改落后的 Help，放行后打开 Help。
    func testQueuedDeepLinkIsReleasedAsHelp() {
        guardState.environmentSettled = false
        let router = makeRouter()
        router.open(RouteRequest(route: "FindOrder", values: legacyParams, from: .deeplink))
        XCTAssertTrue(router.hasPendingLaunchIntent)
        XCTAssertTrue(router.path.isEmpty)
        guardState.environmentSettled = true
        router.drainLaunchQueue(
            readiness: LaunchReadiness(environmentSettled: true, privacy: .consented, update: .finished(.ok)),
            now: now
        )
        assertLandedOnHelp(router, "排队的深链")
    }

    /// 运行中点击推送：回查到的 route 是 FindOrder（带参数）时，同样落到无参 Help。
    func testPushLookupReturningFindOrderLandsOnHelp() async throws {
        guardState.session = .phoneBound
        let backend = MemoryPendingBackend()
        let router = makeRouter(backend: backend)
        let params = legacyParams
        let landing = PushLanding { _ in .found(route: "FindOrder", params: params) }
        let task = try XCTUnwrap(router.handlePush(messageId: "m1", using: landing))
        await task.value
        assertLandedOnHelp(router, "推送回查")
        assertNoFindOrderPending(backend, "推送回查")
    }

    /// 升级前登记的 FindOrder 待办（无参数）：恢复时落到 Help，记录执行一次后删除。
    func testLegacyPendingFindOrderResumesAsHelp() {
        guardState.session = .phoneBound
        let backend = MemoryPendingBackend()
        let router = makeRouter(backend: backend)
        XCTAssertTrue(router.pendingStore.save(
            action: Router.openRouteAction, values: ["route": .string("FindOrder")], now: now,
            origin: RouteSource.inApp.rawValue
        ))
        router.resumePending()
        assertLandedOnHelp(router, "旧待办恢复")
        XCTAssertNil(backend.read(), "执行 1 次后删除")
    }

    /// 升级前登记的 FindOrder 待办带了参数：恢复时同样落到无参 Help（参数丢弃，不因参数不合 FindOrder schema 被拒）。
    func testLegacyPendingFindOrderWithParamsResumesAsHelpWithoutParams() {
        guardState.session = .phoneBound
        let backend = MemoryPendingBackend()
        let router = makeRouter(backend: backend)
        XCTAssertTrue(router.pendingStore.save(
            action: Router.openRouteAction,
            values: ["route": .string("FindOrder"), "params": .object(legacyParams)],
            now: now,
            origin: RouteSource.push.rawValue
        ))
        router.resumePending()
        assertLandedOnHelp(router, "带参数的旧待办恢复")
        XCTAssertNil(backend.read(), "执行 1 次后删除")
    }

    /// 别的路由不受影响：Help 本身带 article_id 照常带参数打开。
    func testHelpItselfKeepsItsParams() {
        let router = makeRouter()
        router.open(RouteRequest(route: "Help", values: ["article_id": .string("price-compare")], from: .inApp))
        XCTAssertEqual(router.path.map(\.route), ["Help"])
        XCTAssertEqual(router.path.last?.params, ["article_id": .string("price-compare")])
    }
}

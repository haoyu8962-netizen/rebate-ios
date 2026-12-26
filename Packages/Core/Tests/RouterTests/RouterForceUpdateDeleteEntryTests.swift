import Foundation
import Generated
import XCTest
@testable import Router

/// 受限会话也能在强更页注销。所有入口都使用真实路由表，不保存注销待办。
@MainActor
final class RouterForceUpdateDeleteEntryTests: XCTestCase {
    private var guardState = GuardState(
        privacyState: .consented,
        updateState: .belowMin,
        sessionState: .loggedIn,
        environmentSettled: true,
        appVersion: "1.0.0",
        isDebugBuild: false
    )
    private var now: Int64 = 1_000_000

    private func makeRouter(backend: MemoryPendingBackend = MemoryPendingBackend()) -> (Router, PendingActionStore) {
        let store = PendingActionStore(backend: backend, clock: { [unowned self] in now })
        let router = Router(routes: Routes.all, pendingStore: store, state: { [unowned self] in guardState })
        return (router, store)
    }

    private func decide(
        _ route: String,
        fromForceUpdatePage: Bool,
        session: SessionState = .loggedIn
    ) -> GuardDecision {
        var state = guardState
        state.session = session
        state.fromForceUpdatePage = fromForceUpdatePage
        return EntryGuard.decide(
            request: RouteRequest(route: route, from: .inApp), state: state, routes: Routes.all
        )
    }

    func testMemberAndRestrictedSessionCanOpenAndReturn() {
        for session in [SessionState.loggedIn, .restricted] {
            guardState.session = session
            let backend = MemoryPendingBackend()
            let (router, store) = makeRouter(backend: backend)
            router.enterForceUpdate()
            let decision = router.openFromForceUpdatePage(RouteRequest(route: "DeleteAccount", from: .inApp))
            XCTAssertEqual(decision.kind, .open)
            XCTAssertEqual(decision.route, "DeleteAccount")
            XCTAssertEqual(decision.reason, GuardReason.forceUpdateException)
            XCTAssertEqual(router.path.map(\.route), [RoutePolicy.forceUpdate, "DeleteAccount"])
            XCTAssertEqual(router.path.last?.fromForceUpdatePage, true)
            XCTAssertTrue(router.isOnForceUpdate)
            XCTAssertNil(store.load(now: now))
            XCTAssertNil(backend.read())
            router.enterForceUpdate()
            XCTAssertEqual(router.path.count, 2)
            router.path.removeLast()
            XCTAssertEqual(router.path.map(\.route), [RoutePolicy.forceUpdate])
        }
    }

    func testGuestSeesRestrictedLoginWithoutPendingAction() {
        guardState.session = .guest
        let (router, store) = makeRouter()
        router.enterForceUpdate()
        let decision = router.openFromForceUpdatePage(RouteRequest(route: "DeleteAccount", from: .inApp))
        XCTAssertEqual(decision.kind, .requireLogin)
        XCTAssertEqual(decision.reason, GuardReason.loginRequired)
        XCTAssertEqual(router.path.map(\.route), [RoutePolicy.forceUpdate, RoutePolicy.login])
        XCTAssertEqual(router.path.last?.fromForceUpdatePage, true)
        XCTAssertNil(store.load(now: now))
    }

    func testBasicModeRequiresConsentAndRechecksSession() {
        guardState.privacy = .basicMode
        let backend = MemoryPendingBackend()
        let (router, _) = makeRouter(backend: backend)
        router.enterForceUpdate()
        let first = router.openFromForceUpdatePage(RouteRequest(route: "DeleteAccount", from: .inApp))
        XCTAssertEqual(first.kind, .requireConsent)
        XCTAssertTrue(router.consentRequested)
        XCTAssertEqual(router.path.map(\.route), [RoutePolicy.forceUpdate])
        XCTAssertNil(backend.read())

        guardState.privacy = .consented
        router.consentResolved(granted: true)
        XCTAssertEqual(router.lastDecision?.kind, .open)
        XCTAssertEqual(router.lastDecision?.reason, GuardReason.forceUpdateException)
        XCTAssertEqual(router.path.map(\.route), [RoutePolicy.forceUpdate, "DeleteAccount"])
        XCTAssertEqual(router.path.last?.fromForceUpdatePage, true)
        XCTAssertNil(backend.read())
    }

    func testUnreleasedRouteStillFailsClosed() {
        var routes = Routes.all
        routes.removeValue(forKey: "DeleteAccount")
        guardState.fromForceUpdatePage = true
        let decision = EntryGuard.decide(
            request: RouteRequest(route: "DeleteAccount", from: .inApp), state: guardState, routes: routes
        )
        XCTAssertEqual(decision.kind, .upgrade)
        XCTAssertEqual(decision.reason, GuardReason.unknownRoute)
        XCTAssertNil(decision.route)
    }

    /// 不是从强更页发起的 DeleteAccount：仍进强更页（名单要求本次由强更页发起）。
    func testGuardDeleteAccountWithoutForceUpdatePageFlagStaysForceUpdate() {
        let decision = decide("DeleteAccount", fromForceUpdatePage: false)
        XCTAssertEqual(decision.kind, .forceUpdate)
        XCTAssertEqual(decision.route, RoutePolicy.forceUpdate)
        XCTAssertEqual(decision.reason, GuardReason.forceUpdateRequired)
    }

    /// 不在次要入口名单里的 Settings：从强更页发起也仍是 forceUpdate（过渡改动只影响名单内路由）。
    func testGuardSettingsFromForceUpdatePageStaysForceUpdate() {
        let decision = decide("Settings", fromForceUpdatePage: true)
        XCTAssertEqual(decision.kind, .forceUpdate)
        XCTAssertEqual(decision.route, RoutePolicy.forceUpdate)
        XCTAssertEqual(decision.reason, GuardReason.forceUpdateRequired)
    }

    /// 已发布的次要入口不受影响：PrivacyCenter 从强更页仍 open / force_update_exception。
    func testGuardPrivacyCenterFromForceUpdatePageStillOpens() {
        for session in [SessionState.guest, .loggedIn, .restricted] {
            let decision = decide("PrivacyCenter", fromForceUpdatePage: true, session: session)
            XCTAssertEqual(decision.kind, .open, session.rawValue)
            XCTAssertEqual(decision.route, "PrivacyCenter", session.rawValue)
            XCTAssertEqual(decision.reason, GuardReason.forceUpdateException, session.rawValue)
        }
    }

    /// 强更页次要入口只认 App 内来源：推送带 DeleteAccount 仍进强更页（不因过渡改成升级提示）。
    func testGuardDeleteAccountFromPushWithForceUpdateFlagStaysForceUpdate() {
        var state = guardState
        state.fromForceUpdatePage = true
        let decision = EntryGuard.decide(
            request: RouteRequest(route: "DeleteAccount", from: .push),
            state: state,
            routes: Routes.all
        )
        XCTAssertEqual(decision.kind, .forceUpdate)
        XCTAssertEqual(decision.reason, GuardReason.forceUpdateRequired)
    }
}

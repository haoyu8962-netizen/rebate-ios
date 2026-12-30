@testable import Couli
import CouliNetwork
import Foundation
import Login
import Router
import Search
import Session
import Trade
import Update
import XCTest

/// 搜索购买登录的真实装配。先让游客收到 10001，后续所有 open 均由本机假服务拒绝，绝不外跳。
@MainActor
class SearchPurchaseLoginCase: MeTestCase {
    struct Screen {
        let app: MeAppFixture
        let search: AppSearch
        let source: RouteDestination
        let page: SearchPageConfig?
    }

    let path = "/v1/links/L1/open"
    let backend = UserDefaultsPendingBackend()

    override func setUpWithError() throws {
        try super.setUpWithError()
        let pending = UserDefaultsPendingBackend()
        let original = pending.read()
        pending.delete()
        addTeardownBlock {
            let pending = UserDefaultsPendingBackend()
            if let original {
                pending.write(original)
            } else {
                pending.delete()
            }
        }
        script.fail("POST " + path, 10001)
        script.ok("POST /v1/auth/login/sms", """
        {"user_id":"member","is_new_user":false,
         "tokens":{"access_token":"at-member","refresh_token":"rt-member","session_scope":"full"}}
        """)
    }

    func mounted(_ app: MeAppFixture) -> AppSearch {
        let trade = AppTrade(
            network: app.network, config: app.config, privacy: app.routing.privacy, routing: app.routing,
            login: app.login, credentialsReadable: { true }, track: { _, _ in }
        )
        trade.overrides.mark("taobao", status: "on")
        return AppSearch(
            network: app.network, config: app.config, privacy: app.routing.privacy, routing: app.routing,
            trade: trade, restorationDefaults: defaults, credentialsReadable: { true }
        )
    }

    func guestAtLogin(update: StubUpdateChecker = StubUpdateChecker(.success(UpdateFixtures.ok))) async throws
        -> Screen {
        let app = make(account: nil, update: update)
        await app.loadConfig()
        let search = mounted(app)
        app.router.open(RouteRequest(route: "Search", from: .inApp))
        let source = try XCTUnwrap(app.router.path.last)
        XCTAssertFalse(source.readonly)
        let page = search.searchPage(source)
        page.onBuy([
            "product_key": "tb:milk", "platform": "taobao", "availability": "ok", "link_id": "L1",
            "rebate_basis": "normal", "price_fen": 5600, "coupon_fen": 1000, "final_price_fen": 4600,
            "rebate_min_fen": 120, "rebate_max_fen": 120,
        ])
        await waitUntil("游客购买未进入登录页") { app.router.path.last?.route == RoutePolicy.login }
        XCTAssertEqual(app.router.path.compactMap(\.route), ["Search", "Login"])
        XCTAssertTrue(app.login.purchaseLogin)
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertNil(requests("POST", path).first?.header("Authorization"))
        script.fail("POST " + path, 50305)
        return Screen(app: app, search: search, source: source, page: page)
    }

    func background(_ screen: Screen) throws -> SearchRouteRestoration.Saved {
        screen.search.trade?.sceneChanged(active: false)
        XCTAssertTrue(screen.search.restoration.sceneEnteredBackground())
        let data = try XCTUnwrap(defaults.data(forKey: SearchRouteRestoration.dataKey))
        return try JSONDecoder().decode(SearchRouteRestoration.Saved.self, from: data)
    }

    func interruptedGuest() async throws {
        let guest = try await guestAtLogin()
        let saved = try background(guest)
        XCTAssertNotNil(saved.loginPurchase)
        XCTAssertNil(saved.loginPurchase?.scope.epoch)
        XCTAssertNotNil(backend.read())
    }

    func restored(_ app: MeAppFixture, bind: Bool = true) throws -> Screen {
        let search = mounted(app)
        XCTAssertEqual(app.router.path.compactMap(\.route), ["Search"])
        let source = try XCTUnwrap(app.router.path.last)
        let page = bind ? search.searchPage(source) : nil
        XCTAssertTrue(app.login.purchaseLogin)
        return Screen(app: app, search: search, source: source, page: page)
    }

    func loginBySMS(_ app: MeAppFixture) async {
        XCTAssertEqual(app.router.path.last?.route, RoutePolicy.login)
        let result = await app.login.service.login(
            phone: "13800138000", code: "123456", consentAtMillis: 100, invite: "", restricted: false
        )
        XCTAssertEqual(result.stateRaw, LoginOutcome.loggedIn)
        XCTAssertEqual(app.login.account, "member")
        XCTAssertEqual(app.router.path.compactMap(\.route), ["Search"])
    }

    func assertSingleReplay(_ screen: Screen) async throws {
        await waitUntil("原点击没有继续") { self.requests("POST", self.path).count > 1 }
        screen.page?.purchaseController?.resumeAfterLogin()
        screen.search.trade?.sceneChanged(active: false)
        screen.search.trade?.sceneChanged(active: true)
        await quietWindow(0.2)
        let records = requests("POST", path)
        let key = try XCTUnwrap(records.first?.header("Idempotency-Key"))
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.last?.header("Idempotency-Key"), key)
        XCTAssertNotNil(records.last?.header("Authorization"))
        XCTAssertEqual(records.last?.body, records.first?.body)
        XCTAssertNil(backend.read())
    }
}

/// [AC-S1-04] APP-05a 共性 24。会话写入后、完成通知前用户退出，登录服务只同步会话，不再恢复待办。
@MainActor
final class SearchLoginCommitRaceTests: SearchPurchaseLoginCase {
    private enum Stage { case warm, bound, unbound }

    private func prepare(_ stage: Stage) async throws -> Screen {
        if stage == .warm {
            return try await guestAtLogin()
        }
        try await interruptedGuest()
        let app = make(account: nil)
        let screen = try restored(app, bind: stage == .bound)
        await app.loadConfig()
        app.router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
        XCTAssertEqual(app.router.path.compactMap(\.route), ["Search", "Login"])
        XCTAssertTrue(app.login.purchaseLogin)
        return screen
    }

    private func saveSession(_ app: MeAppFixture) throws {
        try app.tokens.save(access: "at-member", refresh: "rt-member", scope: "full", account: "member")
        app.login.phone.record(true, generation: app.client.sessionGeneration)
        XCTAssertTrue(app.login.loggedIn)
        XCTAssertEqual(app.router.path.last?.route, RoutePolicy.login)
    }

    private func abandoned(
        _ stage: Stage, leave: @MainActor (MeAppFixture) -> Void = { $0.router.removeRoute(RoutePolicy.login) }
    ) async throws {
        let screen = try await prepare(stage)
        let app = screen.app
        try saveSession(app)
        leave(app)
        app.login.host.sessionSynced()
        XCTAssertEqual(app.login.account, "member")
        XCTAssertEqual(app.router.path.last?.id, screen.source.id)
        await quietWindow(0.2)
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertNil(backend.read())
        XCTAssertFalse(app.login.purchaseLogin)
        // 未绑定时也先保存一次，不能把被用户放弃的点击记到新会话名下。
        let saved = try background(screen)
        XCTAssertNil(saved.loginPurchase)
        let page = screen.page ?? screen.search.searchPage(screen.source)
        let purchase = try XCTUnwrap(page.purchaseController)
        screen.search.restoration.sceneBecameActive()
        screen.search.trade?.sceneChanged(active: true)
        purchase.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertNil(purchase.loginPurchaseMark(for: .search))
        XCTAssertNil(backend.read())
        XCTAssertEqual(requests("POST", path).count, 1)
    }

    func testWarmLoginRemovedAfterCommitDoesNotResumeOnSessionSync() async throws {
        try await abandoned(.warm)
    }

    func testBoundLoginRemovedAfterCommitDoesNotResumeOnSessionSync() async throws {
        try await abandoned(.bound)
    }

    func testUnboundLoginRemovedAfterCommitCannotAdoptTheSavedSession() async throws {
        try await abandoned(.unbound)
    }

    func testCloseButtonAfterCommitAbandonsWarmPurchase() async throws {
        try await abandoned(.warm) { $0.login.pageConfig(restricted: false).onClose() }
    }

    func testBackSwipeAfterCommitAbandonsRestoredPurchase() async throws {
        try await abandoned(.bound) { $0.router.path.removeLast() }
    }

    func testHostConfirmedLoginClosesBeforeSessionChangeAndResumesOnce() async throws {
        let screen = try await prepare(.bound)
        let app = screen.app
        try saveSession(app)
        app.login.host.closeLogin()
        app.login.host.sessionChanged()
        XCTAssertEqual(app.router.path.last?.id, screen.source.id)
        try await assertSingleReplay(screen)
    }

    func testConfirmedSMSLoginInBackgroundContinuesOnceAfterSameSessionRestart() async throws {
        let guest = try await guestAtLogin()
        guest.search.trade?.sceneChanged(active: false)
        await loginBySMS(guest.app)
        let saved = try background(guest)
        let session = try XCTUnwrap(guest.app.tokens.readSession())
        let epoch = try XCTUnwrap(session.loginEpoch)
        XCTAssertEqual(saved.loginPurchase?.scope.epoch, epoch)
        XCTAssertEqual(requests("POST", path).count, 1)
        let app = make(account: "member")
        try app.tokens.save(
            access: session.access, refresh: session.refresh, scope: session.scope,
            account: session.account, loginEpoch: epoch
        )
        let screen = try restored(app)
        await app.loadConfig()
        try await assertSingleReplay(screen)
    }
}

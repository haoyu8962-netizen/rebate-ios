@testable import Couli
import CouliNetwork
import Foundation
import Login
import Router
import Search
import Session
import Trade
import XCTest

/// [AC-S1-04] BR-ID-10、BR-INV-03。用真实第三方登录流程，仅替换授权器和 HTTP 传输。
@MainActor
final class SearchOAuthPurchaseHoldTests: MeTestCase {
    private struct Screen {
        let app: MeAppFixture
        let search: AppSearch
        let page: SearchPageConfig
    }

    private let path = "/v1/links/L1/open"
    private let backend = UserDefaultsPendingBackend()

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
        script.ok("POST /v1/auth/oauth-attempts", """
        {"attempt_id":"att-1","nonce":"nonce-for-test-0001","expire_at":"2099-01-01T00:10:00+08:00"}
        """)
    }

    private func screen(_ app: MeAppFixture) throws -> Screen {
        let trade = AppTrade(
            network: app.network, config: app.config, privacy: app.routing.privacy, routing: app.routing,
            login: app.login, credentialsReadable: { true }, track: { _, _ in }
        )
        trade.overrides.mark("taobao", status: "on")
        let search = AppSearch(
            network: app.network, config: app.config, privacy: app.routing.privacy, routing: app.routing,
            trade: trade, restorationDefaults: defaults, credentialsReadable: { true }
        )
        XCTAssertEqual(app.router.path.compactMap(\.route), ["Search"])
        let page = search.searchPage(try XCTUnwrap(app.router.path.last))
        XCTAssertNotNil(page.purchaseController)
        return Screen(app: app, search: search, page: page)
    }

    private func signIn(newUser: Bool) async throws -> Screen {
        let app = make(account: nil)
        await app.loadConfig()
        app.router.open(RouteRequest(route: "Search", from: .inApp))
        let source = try screen(app)
        source.page.onBuy([
            "product_key": "tb:milk", "platform": "taobao", "availability": "ok", "link_id": "L1",
            "rebate_basis": "normal", "price_fen": 5600, "coupon_fen": 1000, "final_price_fen": 4600,
            "rebate_min_fen": 120, "rebate_max_fen": 120,
        ])
        await waitUntil("游客购买未进入登录页") { app.router.path.last?.route == RoutePolicy.login }
        XCTAssertTrue(app.login.purchaseLogin)
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertNil(requests("POST", path).first?.header("Authorization"))
        script.fail("POST " + path, 50305)
        script.ok("POST /v1/auth/login/wechat", """
        {"user_id":"user-oauth","is_new_user":\(newUser),
         "tokens":{"access_token":"at-o","refresh_token":"rt-o","session_scope":"full"}}
        """)
        if !newUser {
            script.on("GET /v1/me", .hold)
        }
        let wechat = AppFakeAuthorizer(OAuthProvider.wechat)
        app.login.oauth.authorizers = [OAuthProvider.wechat: wechat]
        let model = LoginViewModel(config: app.login.pageConfig(restricted: false))
        model.toggleAgreement()
        model.startOAuth(OAuthProvider.wechat)
        await waitUntil("授权器未启动") { wechat.authorizing }
        wechat.complete(.credential(.wechat(code: "fixture-code")))
        await waitUntil("登录后未回搜索页") { app.login.loggedIn && app.router.path.last?.route == "Search" }
        XCTAssertNil(app.login.bindGuide)
        XCTAssertNil(app.me.registrationInvite)
        return source
    }

    private func waitingForProfile() async throws -> (Screen, Int) {
        let source = try await signIn(newUser: false)
        let app = source.app
        await waitUntil("老用户的手机号查询没有挂起") {
            app.router.pendingHeld && !WalletStubProtocol.heldIds.isEmpty
        }
        let request = try XCTUnwrap(requests("GET", "/v1/me").first)
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(request.id))
        XCTAssertTrue(app.login.phoneSync.querying(generation: app.client.sessionGeneration))
        source.page.purchaseController?.resumeAfterLogin()
        app.routing.launchConditionsChanged()
        await settle()
        XCTAssertTrue(app.router.pendingHeld)
        XCTAssertTrue(app.login.purchaseLogin)
        XCTAssertEqual(requests("POST", path).count, 1)
        return (source, request.id)
    }

    private func finishProfile(_ request: Int, app: MeAppFixture) async {
        script.ok("GET /v1/me", MeSamples.me(account: "user-oauth", phoneBound: false))
        WalletStubProtocol.release(request, with: .envelope(code: 50001, data: "{}", headers: [:]))
        await waitUntil("查手机号失败后未释放暂缓") { !app.router.pendingHeld }
    }

    private func interruptedWhileHeld() async throws -> String {
        let (source, request) = try await waitingForProfile()
        let epoch = try XCTUnwrap(source.app.tokens.loginEpoch)
        let record = try XCTUnwrap(backend.read())
        source.search.trade?.sceneChanged(active: false)
        XCTAssertTrue(source.search.restoration.sceneEnteredBackground())
        let data = try XCTUnwrap(defaults.data(forKey: SearchRouteRestoration.dataKey))
        let saved = try JSONDecoder().decode(SearchRouteRestoration.Saved.self, from: data)
        XCTAssertEqual(saved.loginPurchase?.scope.epoch, epoch, "暂缓期间也要保存这次点击的登录归属")
        XCTAssertTrue(source.app.router.pendingHeld)
        XCTAssertEqual(backend.read(), record)
        // 只在完成快照后收掉旧进程的假请求，来源页保持后台。失败不重置计时。
        await finishProfile(request, app: source.app)
        XCTAssertEqual(backend.read(), record)
        XCTAssertEqual(requests("POST", path).count, 1)
        return epoch
    }

    private func restart(epoch: String) async throws -> Screen {
        let app = make(account: "user-oauth")
        try app.tokens.save(access: "at-o", refresh: "rt-o", scope: "full", account: "user-oauth", loginEpoch: epoch)
        let source = try screen(app)
        await app.loadConfig()
        await waitUntil("配置尚未就绪") {
            app.config.appliedFetchId > 0 && source.search.trade?.platformStatus("taobao") == "on"
        }
        return source
    }

    private func assertSingleReplay(_ source: Screen) async throws {
        await waitUntil("原购买没有继续") { self.requests("POST", self.path).count > 1 }
        source.page.purchaseController?.resumeAfterLogin()
        source.search.trade?.sceneChanged(active: false)
        source.search.trade?.sceneChanged(active: true)
        await settle()
        let records = requests("POST", path)
        let key = try XCTUnwrap(records.first?.header("Idempotency-Key"))
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.last?.header("Idempotency-Key"), key)
        XCTAssertNotNil(records.last?.header("Authorization"))
        XCTAssertEqual(records.last?.body, records.first?.body)
        XCTAssertNil(backend.read())
    }

    func testHeldOAuthPurchaseResumesOnceInSameLoginAfterRestart() async throws {
        let epoch = try await interruptedWhileHeld()
        let source = try await restart(epoch: epoch)
        try await assertSingleReplay(source)
    }

    func testLaterLoginToSameAccountCannotTakeHeldPurchase() async throws {
        let previous = try await interruptedWhileHeld()
        let next = SessionLoginEpoch.make()
        XCTAssertNotEqual(previous, next)
        let source = try await restart(epoch: next)
        source.page.purchaseController?.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertFalse(source.app.login.purchaseLogin)
        XCTAssertNil(backend.read())
        XCTAssertEqual(requests("POST", path).count, 1)
    }

    func testExpiredHeldPurchaseCannotRestartItsTimerOnRelaunch() async throws {
        let epoch = try await interruptedWhileHeld()
        let store = PendingActionStore(backend: backend)
        let saved = try XCTUnwrap(store.load(now: store.now))
        XCTAssertTrue(store.save(action: saved.action, values: saved.paramValues, now: store.now - 601_000,
                                 origin: saved.origin))
        let source = try await restart(epoch: epoch)
        source.page.purchaseController?.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertNil(backend.read())
        XCTAssertEqual(requests("POST", path).count, 1)
    }

    func testOpeningAnotherCardWhileHeldCancelsPurchaseBeforeProfileReturns() async throws {
        let (source, request) = try await waitingForProfile()
        source.page.onOpenProduct("taobao", "tb:tea", nil)
        XCTAssertEqual(source.app.router.path.last?.route, "ProductDetail")
        XCTAssertNil(backend.read(), "已经转去看另一件商品，原购买不得留到手机号查询结束")
        source.app.router.path.removeLast()
        await finishProfile(request, app: source.app)
        source.page.purchaseController?.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertNil(backend.read())
    }

    func testNewOAuthAccountSkipsBothGuidesAndContinuesPurchaseOnce() async throws {
        let source = try await signIn(newUser: true)
        XCTAssertFalse(source.app.router.pendingHeld)
        try await assertSingleReplay(source)
        XCTAssertEqual(source.app.router.path.compactMap(\.route), ["Search"])
        XCTAssertNil(source.app.login.bindGuide)
        XCTAssertNil(source.app.me.registrationInvite)
    }
}

extension SearchOAuthPurchaseHoldTests {
    private func assertNoSavedPurchase(_ source: Screen) throws {
        XCTAssertTrue(source.search.restoration.sceneEnteredBackground())
        let data = try XCTUnwrap(defaults.data(forKey: SearchRouteRestoration.dataKey))
        let saved = try JSONDecoder().decode(SearchRouteRestoration.Saved.self, from: data)
        XCTAssertEqual(saved.entries.map(\.route), ["Search"])
        XCTAssertNil(saved.loginPurchase, "旧购买不属于当前这次登录")
    }

    private func changeLoginDuringProfile(to account: String) async throws {
        let (source, request) = try await waitingForProfile()
        let app = source.app
        let epoch = try XCTUnwrap(app.tokens.loginEpoch)
        let version = app.login.sessionVersion
        try app.switchAccount(to: account)
        XCTAssertNotEqual(app.tokens.loginEpoch, epoch)
        XCTAssertGreaterThan(app.login.sessionVersion, version)
        XCTAssertFalse(app.login.purchaseLogin)
        await finishProfile(request, app: app)
        source.page.purchaseController?.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertEqual(requests("POST", path).count, 1, "会话变化和迟到的资料结果都不能续发原购买")
        XCTAssertNil(backend.read())
        source.search.trade?.sceneChanged(active: false)
        try assertNoSavedPurchase(source)
    }

    func testSwitchingAccountsDuringProfileCannotReplayHeldPurchase() async throws {
        try await changeLoginDuringProfile(to: "other-account")
    }

    func testSameAccountNewLoginDuringProfileCannotReplayHeldPurchase() async throws {
        try await changeLoginDuringProfile(to: "user-oauth")
    }

    func testSnapshotBetweenSessionSaveAndNotificationCannotAdoptOldClick() async throws {
        let (source, request) = try await waitingForProfile()
        let app = source.app
        let version = app.login.sessionVersion
        let trade = try XCTUnwrap(source.search.trade)
        // 将已有的 switchAccount 拆在凭据落盘与会话通知之间，模拟此时系统要求保存场景。
        app.client.signOut()
        try app.tokens.save(access: "at-b", refresh: "rt-b", scope: "full", account: "member-b")
        app.login.phone.record(true, generation: app.client.sessionGeneration)
        XCTAssertEqual(app.login.sessionVersion, version)
        trade.sceneChanged(active: false)
        try assertNoSavedPurchase(source)
        app.routing.sessionStateChanged(resumePending: false)
        XCTAssertGreaterThan(app.login.sessionVersion, version)
        try assertNoSavedPurchase(source)
        XCTAssertNil(backend.read())
        await finishProfile(request, app: app)
        trade.sceneChanged(active: true)
        source.page.purchaseController?.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertEqual(requests("POST", path).count, 1)
    }

    func testSessionRevokedDuringProfileCannotGivePurchaseToRelogin() async throws {
        let (source, request) = try await waitingForProfile()
        let app = source.app
        script.ok("GET /v1/me", MeSamples.me(account: "later-account"))
        WalletStubProtocol.release(request, with: .envelope(code: 10404, data: "null", headers: [:]))
        await waitUntil("会话吊销后未进入重新登录") {
            !app.login.loggedIn && app.router.path.last?.route == RoutePolicy.login
        }
        XCTAssertTrue(app.login.pageConfig(restricted: false).sessionExpired)
        XCTAssertFalse(app.login.purchaseLogin)
        XCTAssertNil(backend.read())
        try app.loginCompleted(as: "later-account")
        app.router.removeRoute(RoutePolicy.login)
        source.page.purchaseController?.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertNil(backend.read())
    }

    func testProfileFailureInUnchangedLoginStillReplaysPurchaseOnce() async throws {
        let (source, request) = try await waitingForProfile()
        await finishProfile(request, app: source.app)
        try await assertSingleReplay(source)
    }
}

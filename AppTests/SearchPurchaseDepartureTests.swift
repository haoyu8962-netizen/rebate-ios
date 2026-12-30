@testable import Couli
import Foundation
import Login
import Router
import Trade
import Update
import XCTest

/// [AC-S1-04] [AC-S1-81] 规划 03 §4.4、§4.5。真实路由、登录与场景恢复，HTTP 只走 WalletStubProtocol。
@MainActor
final class SearchPurchaseDepartureTests: MeTestCase {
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
    }

    private func mounted(_ app: MeAppFixture) -> AppSearch {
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

    private func interrupted(detail: Bool = false, openAgreement: Bool = false) async throws {
        let app = make(account: nil)
        await app.loadConfig()
        let search = mounted(app)
        let card: TradeObject = [
            "product_key": "tb:milk", "platform": "taobao", "availability": "ok", "link_id": "L1",
            "rebate_basis": "normal", "price_fen": 5600, "coupon_fen": 1000, "final_price_fen": 4600,
            "rebate_min_fen": 120, "rebate_max_fen": 120,
        ]
        app.router.open(RouteRequest(route: "Search", from: .inApp))
        let page = search.searchPage(try XCTUnwrap(app.router.path.last))
        let purchase: OpenPurchaseController
        if detail {
            page.onOpenProduct("taobao", "tb:milk", nil)
            let product = search.productPage(try XCTUnwrap(app.router.path.last))
            purchase = try XCTUnwrap(product.purchase)
            product.onBuyIntent(card)
        } else {
            purchase = try XCTUnwrap(page.purchaseController)
            page.onBuy(card)
        }
        await waitUntil("游客购买未进入登录页") { app.router.path.last?.route == PurchaseRoutes.login }
        XCTAssertTrue(app.login.purchaseLogin)
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertNil(requests("POST", path).first?.header("Authorization"))
        if openAgreement {
            app.login.pageConfig(restricted: false).onAgreement("privacy")
            XCTAssertEqual(app.router.path.compactMap(\.route), ["Search", "Login", "Agreement"])
        }
        XCTAssertTrue(search.restoration.sceneEnteredBackground())
        let data = try XCTUnwrap(defaults.data(forKey: SearchRouteRestoration.dataKey))
        let saved = try JSONDecoder().decode(SearchRouteRestoration.Saved.self, from: data)
        XCTAssertNotNil(saved.loginPurchase)
        if openAgreement {
            XCTAssertEqual(saved.entries.map(\.route), ["Search"])
            XCTAssertNil(saved.loginPurchase?.scope.epoch)
        }
        XCTAssertFalse(purchase.isLeft)
        script.fail("POST " + path, 50305)
    }

    func testOpeningAnotherProductCancelsSearchPurchaseBeforeConfigArrives() async throws {
        try await interrupted()
        let app = make()
        let search = mounted(app)
        let source = try XCTUnwrap(app.router.path.last)
        let page = search.searchPage(source)
        let purchase = try XCTUnwrap(page.purchaseController)
        let trade = try XCTUnwrap(search.trade)
        XCTAssertFalse(trade.canBeginOnPage(source.id))
        XCTAssertNotNil(purchase.loginPurchaseMark(for: .search))
        XCTAssertTrue(app.login.purchaseLogin)

        page.onOpenProduct("taobao", "tb:tea", nil)
        XCTAssertEqual(app.router.path.compactMap(\.route), ["Search", "ProductDetail"])
        XCTAssertEqual(app.router.path.last?.params["product_key"]?.stringValue, "tb:tea")
        XCTAssertNil(backend.read(), "用户已点开另一件商品，旧购买应当场作废")
        XCTAssertFalse(app.login.purchaseLogin)
        app.router.path.removeLast()
        XCTAssertEqual(app.router.path.last?.id, source.id)
        await app.loadConfig()
        await waitUntil("尚未收到可购买的配置") {
            app.config.appliedFetchId > 0 && trade.canBeginOnPage(source.id) && trade.platformStatus("taobao") == "on"
        }
        purchase.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertFalse(purchase.isLeft)
        XCTAssertNil(purchase.current)
        XCTAssertNil(backend.read())
        XCTAssertEqual(requests("POST", path).count, 1, "返回搜索后不得以登录身份重放旧购买")
    }

    func testBackgroundLoginAndAgreementPreserveSearchPurchaseUntilReturn() async throws {
        try await interrupted()
        let app = make(account: nil)
        let search = mounted(app)
        let page = search.searchPage(try XCTUnwrap(app.router.path.last))
        let purchase = try XCTUnwrap(page.purchaseController)
        let trade = try XCTUnwrap(search.trade)
        trade.sceneChanged(active: false)
        await app.loadConfig()
        trade.sceneChanged(active: true)
        XCTAssertNotNil(purchase.loginPurchaseMark(for: .search))
        app.router.path.append(RouteDestination(route: PurchaseRoutes.login))
        app.router.path.append(RouteDestination(route: "Agreement"))
        app.router.removeRoute("Agreement")
        XCTAssertTrue(app.login.purchaseLogin)
        try app.loginCompleted(as: "member")
        XCTAssertEqual(requests("POST", path).count, 1)
        app.router.removeRoute(PurchaseRoutes.login)
        await waitUntil("完成登录返回后未继续原购买") { self.requests("POST", self.path).count > 1 }
        purchase.resumeAfterLogin()
        await settle()
        let records = requests("POST", path)
        XCTAssertEqual(records.count, 2)
        XCTAssertNotNil(records.last?.header("Authorization"))
        XCTAssertEqual(records.last?.header("Idempotency-Key"), records.first?.header("Idempotency-Key"))
        XCTAssertNil(backend.read())
    }

    private enum BlockedLaunch {
        case readonlyDetail
        case forceUpdate
    }

    /// 检查中保留待办，结论到达后仅允许清除保存的那一次点击。
    private func blockedRestart(_ launch: BlockedLaunch, replacing field: String? = nil) async throws {
        try await interrupted(detail: launch == .readonlyDetail)
        let checker = StubUpdateChecker(nil)
        let app = make(account: nil, update: checker)
        let search = mounted(app)
        XCTAssertFalse(search.restoration.launchActionFinished)
        XCTAssertTrue(app.login.purchaseLogin)
        let action = PurchasePendingKeys.action
        var record = try XCTUnwrap(app.router.pendingAction(action))
        if let field {
            let value = field == PurchasePendingKeys.owner ? UUID().uuidString.lowercased() : "2"
            XCTAssertNotEqual(record[field] as? String, value)
            record[field] = value
            XCTAssertTrue(app.router.registerAction(action, params: record))
        }
        let before = try XCTUnwrap(backend.read())
        checker.deliver(launch == .readonlyDetail ? .failure : .success(UpdateFixtures.force))
        XCTAssertTrue(search.restoration.launchActionFinished)
        if launch == .readonlyDetail {
            XCTAssertEqual(app.router.path.compactMap(\.route), ["Search", "ProductDetail"])
            XCTAssertEqual(app.router.path.map(\.readonly), [true, true])
        } else {
            XCTAssertEqual(app.router.path.compactMap(\.route), [RoutePolicy.forceUpdate])
        }
        if field == nil {
            XCTAssertNil(backend.read())
            XCTAssertFalse(app.login.purchaseLogin, "普通登录不能被丢弃的购买影响")
        } else {
            XCTAssertEqual(backend.read(), before)
            XCTAssertTrue(app.login.purchaseLogin)
        }
        XCTAssertEqual(requests("POST", path).count, 1)
    }

    func testUnknownVersionRestoresReadonlyDetailAndDiscardsPurchase() async throws {
        try await blockedRestart(.readonlyDetail)
    }

    func testBelowMinimumVersionDiscardsSearchPurchase() async throws {
        try await blockedRestart(.forceUpdate)
    }

    func testUnknownVersionLeavesSameOwnersNewerClickAlone() async throws {
        try await blockedRestart(.readonlyDetail, replacing: PurchasePendingKeys.attempt)
    }

    func testBelowMinimumVersionLeavesAnotherOwnersPurchaseAlone() async throws {
        try await blockedRestart(.forceUpdate, replacing: PurchasePendingKeys.owner)
    }
}

extension SearchPurchaseDepartureTests {
    /// 一次同步进出，不让异步栈观察把中间确实打开过的帮助页漏掉。
    private func visitHelp(bindBeforeOpening: Bool) async throws {
        try await interrupted()
        let app = make()
        let search = mounted(app)
        let source = try XCTUnwrap(app.router.path.last)
        let trade = try XCTUnwrap(search.trade)
        let bound = bindBeforeOpening ? search.searchPage(source) : nil
        XCTAssertFalse(trade.canBeginOnPage(source.id))
        XCTAssertTrue(app.login.purchaseLogin)
        app.router.open(RouteRequest(route: "Help", from: .inApp))
        XCTAssertEqual(app.router.path.compactMap(\.route), ["Search", "Help"])
        XCTAssertNil(backend.read(), "已主动进入帮助页，不能保留旧购买")
        app.router.removeRoute("Help")
        XCTAssertEqual(app.router.path.last?.id, source.id)
        let purchase = try XCTUnwrap((bound ?? search.searchPage(source)).purchaseController)
        await app.loadConfig()
        await waitUntil("新配置尚未允许购买") {
            app.config.appliedFetchId > 0 && trade.canBeginOnPage(source.id) && trade.platformStatus("taobao") == "on"
        }
        purchase.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertNil(purchase.current)
        XCTAssertFalse(app.login.purchaseLogin)
        XCTAssertEqual(requests("POST", path).count, 1)
    }

    func testHelpRoundTripBeforeSearchBindingCancelsRestoredPurchase() async throws {
        try await visitHelp(bindBeforeOpening: false)
    }

    func testHelpRoundTripAfterSearchBindingCancelsRestoredPurchase() async throws {
        try await visitHelp(bindBeforeOpening: true)
    }

    func testGuestCancelsLoginBeforeSearchBindsAndLaterLoginCannotReplay() async throws {
        try await interrupted()
        let app = make(account: nil)
        let search = mounted(app)
        let source = try XCTUnwrap(app.router.path.last)
        app.router.open(RouteRequest(route: PurchaseRoutes.login, from: .inApp))
        XCTAssertEqual(app.router.path.last?.route, PurchaseRoutes.login)
        XCTAssertTrue(app.login.purchaseLogin)
        app.login.pageConfig(restricted: false).onClose()
        XCTAssertEqual(app.router.path.last?.id, source.id)
        XCTAssertNil(backend.read())
        let page = search.searchPage(source)
        let purchase = try XCTUnwrap(page.purchaseController)
        await app.loadConfig()
        try app.loginCompleted(as: "later-account")
        purchase.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertNil(backend.read())
    }

    func testProcessLossWhileReadingLoginAgreementWaitsForActualLogin() async throws {
        try await interrupted(openAgreement: true)
        let app = make(account: nil)
        let search = mounted(app)
        XCTAssertEqual(app.router.path.compactMap(\.route), ["Search"])
        let page = search.searchPage(try XCTUnwrap(app.router.path.last))
        let purchase = try XCTUnwrap(page.purchaseController)
        await app.loadConfig()
        purchase.resumeAfterLogin()
        await settle()
        XCTAssertNotNil(purchase.loginPurchaseMark(for: .search))
        XCTAssertEqual(requests("POST", path).count, 1)
        app.router.open(RouteRequest(route: PurchaseRoutes.login, from: .inApp))
        XCTAssertEqual(app.router.path.last?.route, PurchaseRoutes.login)
        try app.loginCompleted(as: "member")
        XCTAssertEqual(requests("POST", path).count, 1)
        app.router.removeRoute(PurchaseRoutes.login)
        await waitUntil("登录返回后没有继续原购买") { self.requests("POST", self.path).count > 1 }
        purchase.resumeAfterLogin()
        await settle()
        let records = requests("POST", path)
        let key = try XCTUnwrap(records.first?.header("Idempotency-Key"))
        XCTAssertEqual(records.count, 2)
        XCTAssertNotNil(records.last?.header("Authorization"))
        XCTAssertEqual(records.last?.header("Idempotency-Key"), key)
        XCTAssertEqual(records.last?.body, records.first?.body)
        XCTAssertNil(backend.read())
    }

    private func occupiedLaunch(newerAttempt: Bool) async throws {
        try await interrupted()
        let app = make(account: nil)
        app.router.open(RouteRequest(route: "Help", from: .inApp))
        XCTAssertEqual(app.router.path.compactMap(\.route), ["Help"])
        let action = PurchasePendingKeys.action
        var record = try XCTUnwrap(app.router.pendingAction(action))
        if newerAttempt {
            XCTAssertEqual(record["attempt"] as? String, "1")
            record["attempt"] = "2"
            XCTAssertTrue(app.router.registerAction(action, params: record))
        }
        let before = try XCTUnwrap(backend.read())
        let search = mounted(app)
        XCTAssertTrue(search.restoration.launchActionFinished)
        XCTAssertEqual(app.router.path.compactMap(\.route), ["Help"])
        if newerAttempt {
            XCTAssertEqual(backend.read(), before)
            XCTAssertTrue(app.login.purchaseLogin)
        } else {
            XCTAssertNil(backend.read())
            XCTAssertFalse(app.login.purchaseLogin)
        }
        XCTAssertEqual(requests("POST", path).count, 1)
    }

    func testOccupiedLaunchDropsPurchaseWhoseSearchCannotBeRestored() async throws {
        try await occupiedLaunch(newerAttempt: false)
    }

    func testOccupiedLaunchPreservesSameOwnersNewerAttempt() async throws {
        try await occupiedLaunch(newerAttempt: true)
    }
}

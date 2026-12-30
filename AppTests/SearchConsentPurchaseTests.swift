import ClientCore
import Config
@testable import Couli
import CouliNetwork
import Foundation
import MeCore
import Privacy
import Router
import Search
import Trade
import Update
import XCTest

/// 03 §4.4、§4.5。购买页直接请求补同意，等待的不是 Router.open 发起的路由跳转。
/// 走真实 Search → AppTrade → PrivacyController → AppRouting，传输和版本检查只用本地替身。
@MainActor
final class SearchConsentPurchaseTests: SearchPurchaseLoginCase {
    /// MeAppFixture 的请求用假设备，默认设备清理器仍可能访问钥匙串。撤回前只替换它。
    @MainActor
    private final class DeviceCleanupProbe: EnvironmentSwitchCleaning {
        let cleanerName: String
        private(set) var calls = 0

        init(name: String) {
            cleanerName = name
        }

        func cleanForEnvironmentSwitch() throws {
            calls += 1
        }
    }

    private var sample: TradeObject {
        [
            "product_key": "tb:milk", "platform": "taobao", "availability": "ok", "link_id": "L1",
            "rebate_basis": "normal", "price_fen": 5600, "coupon_fen": 1000, "final_price_fen": 4600,
            "rebate_min_fen": 120, "rebate_max_fen": 120,
        ]
    }

    private func assertWaiting(_ app: MeAppFixture) {
        let record = app.router.pendingAction(PurchasePendingKeys.action)
        XCTAssertEqual(record?["kind"] as? String, PurchasePendingKeys.kindConsent)
        XCTAssertEqual(record?["link_id"] as? String, "L1")
        XCTAssertEqual(record?["product_key"] as? String, "tb:milk")
        XCTAssertNil(record?["idempotency_key"])
        XCTAssertTrue(requests("POST", path).isEmpty)
    }

    private func start(_ app: MeAppFixture) throws -> Screen {
        let privacy = app.routing.privacy
        let runner = app.runner
        let trade = AppTrade(
            network: app.network, config: app.config, privacy: privacy, routing: app.routing,
            login: app.login, credentialsReadable: { runner.credentialsReadable }, track: { _, _ in }
        )
        trade.overrides.mark("taobao", status: "on")
        let search = AppSearch(
            network: app.network, config: app.config, privacy: privacy, routing: app.routing,
            trade: trade, restorationDefaults: defaults, credentialsReadable: { runner.credentialsReadable }
        )
        script.fail("POST " + path, 50305)
        XCTAssertEqual(privacy.state.decision, .basicMode)
        XCTAssertFalse(privacy.isPrompting)
        app.router.open(RouteRequest(route: "Search", from: .inApp))
        let source = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(source.route, "Search")
        XCTAssertTrue(source.readonly)
        let page = search.searchPage(source)
        XCTAssertNotNil(page.purchaseController)
        page.onBuy(sample)
        XCTAssertTrue(privacy.isPrompting)
        XCTAssertEqual(app.router.path, [source])
        assertWaiting(app)
        return Screen(app: app, search: search, source: source, page: page)
    }

    private func basic(_ checker: StubUpdateChecker) async throws -> Screen {
        let app = make(account: nil, decision: "basic_mode", update: checker)
        await app.loadConfig()
        let screen = try start(app)
        XCTAssertEqual(checker.calls, 0)
        return screen
    }

    private func checking(_ checker: StubUpdateChecker) async throws -> Screen {
        let screen = try await basic(checker)
        let app = screen.app
        app.routing.privacy.agree()
        XCTAssertEqual(app.routing.privacy.state.decision, .consented)
        XCTAssertFalse(app.routing.privacy.isPrompting)
        XCTAssertEqual(checker.calls, 1)
        XCTAssertEqual(app.routing.guardState.update, .checking)
        // 给隐私观察者安排的恢复任务执行机会，不能在检查还没结果时消费待办。
        await quietWindow(0.1)
        XCTAssertEqual(app.router.path, [screen.source])
        assertWaiting(app)
        return screen
    }

    private func checkAgain(_ screen: Screen, expectedOpens: Int) async throws {
        let page = try XCTUnwrap(screen.page)
        let purchase = try XCTUnwrap(page.purchaseController)
        purchase.resumeAfterConsent()
        screen.app.routing.launchConditionsChanged()
        screen.search.trade?.sceneChanged(active: false)
        screen.search.trade?.sceneChanged(active: true)
        await quietWindow(0.2)
        XCTAssertNil(backend.read())
        XCTAssertEqual(requests("POST", path).count, expectedOpens)
    }

    private func failedWithdrawal() async throws -> (Screen, DeviceCleanupProbe) {
        let app = make(account: nil)
        await app.loadConfig()
        let probe = DeviceCleanupProbe(name: app.network.deviceCleaner.cleanerName)
        app.withdrawal.replace(probe)
        XCTAssertTrue(app.local.markGuideClosed(5))
        app.localFile.failDelete = true
        app.routing.privacy.withdraw()
        XCTAssertEqual(probe.calls, 1)
        XCTAssertTrue(app.runner.isPending)
        XCTAssertFalse(app.runner.credentialsReadable)
        return try (start(app), probe)
    }

    func testFailedCleanupDropsClickBeforeIndependentConsentOnSamePage() async throws {
        let (screen, probe) = try await failedWithdrawal()
        let app = screen.app
        let privacy = app.routing.privacy
        privacy.agree()
        XCTAssertEqual(probe.calls, 2)
        XCTAssertTrue(app.runner.isPending)
        XCTAssertFalse(app.runner.credentialsReadable)
        XCTAssertEqual(privacy.state.decision, .basicMode)
        XCTAssertFalse(privacy.isPrompting)
        XCTAssertFalse(app.router.awaitingConsentResult)
        XCTAssertFalse(app.router.consentRequested)
        XCTAssertNil(backend.read(), "清理没成功，这次点击已结束")
        XCTAssertTrue(requests("POST", path).isEmpty)

        app.localFile.failDelete = false
        privacy.requestFullFunction()
        XCTAssertTrue(privacy.isPrompting)
        privacy.agree()
        XCTAssertEqual(probe.calls, 3)
        XCTAssertTrue(app.runner.credentialsReadable)
        XCTAssertEqual(privacy.state.decision, .consented)
        XCTAssertEqual(app.routing.guardState.update, .ok)
        XCTAssertEqual(app.router.path, [screen.source])
        try await checkAgain(screen, expectedOpens: 0)

        // 同一页可正常发起新点击，避免网络仍被阻断造成假通过。
        try XCTUnwrap(screen.page).onBuy(sample)
        await waitUntil("新点击没有发出") { !self.requests("POST", self.path).isEmpty }
        XCTAssertEqual(requests("POST", path).count, 1)
    }

    func testCleanupFailureDoesNotEraseNewerUnrelatedAction() async throws {
        let (screen, probe) = try await failedWithdrawal()
        let app = screen.app
        XCTAssertTrue(app.router.registerAction("other", params: ["key": "later"]))
        app.routing.privacy.agree()
        XCTAssertEqual(probe.calls, 2)
        XCTAssertEqual(app.routing.privacy.state.decision, .basicMode)
        XCTAssertEqual(app.router.pendingAction("other")?["key"] as? String, "later")
        XCTAssertTrue(requests("POST", path).isEmpty)
    }

    func testGrantedConsentWaitsForSupportedVersionThenOpensOnce() async throws {
        let checker = StubUpdateChecker(nil)
        let screen = try await checking(checker)
        checker.deliver(.success(UpdateFixtures.ok))
        XCTAssertEqual(screen.app.routing.guardState.update, .ok)
        await waitUntil("版本放行后原点击未自动继续") { !self.requests("POST", self.path).isEmpty }
        let first = try XCTUnwrap(requests("POST", path).first)
        XCTAssertNotNil(first.header("Idempotency-Key"))
        XCTAssertNil(first.header("Authorization"))
        XCTAssertEqual(first.json["spm"] as? String, AppSearchSpm.searchList)
        try await checkAgain(screen, expectedOpens: 1)
    }

    func testFailedVersionCheckCannotReplayAfterLaterSuccess() async throws {
        let checker = StubUpdateChecker(nil)
        let screen = try await checking(checker)
        let app = screen.app
        checker.deliver(.failure)
        XCTAssertEqual(app.routing.guardState.update, .unknown)
        await settle()
        XCTAssertNil(backend.read())
        XCTAssertTrue(requests("POST", path).isEmpty)
        checker.outcome = .success(UpdateFixtures.ok)
        screen.search.trade?.sceneChanged(active: false)
        app.routing.sceneEnteredBackground()
        app.routing.sceneBecameActive()
        screen.search.trade?.sceneChanged(active: true)
        XCTAssertEqual(checker.calls, 2)
        XCTAssertEqual(app.routing.guardState.update, .ok)
        XCTAssertEqual(app.router.path, [screen.source])
        try await checkAgain(screen, expectedOpens: 0)
    }

    func testForcedUpdateDiscardsGrantedConsentPurchase() async throws {
        let checker = StubUpdateChecker(nil)
        let screen = try await checking(checker)
        checker.deliver(.success(UpdateFixtures.force))
        XCTAssertEqual(screen.app.routing.guardState.update, .belowMin)
        XCTAssertEqual(screen.app.router.path.first?.route, RoutePolicy.forceUpdate)
        try await checkAgain(screen, expectedOpens: 0)
    }

    func testDeclineCannotReplayWhenUserAgreesAtSecondPrompt() async throws {
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let screen = try await basic(checker)
        let privacy = screen.app.routing.privacy
        privacy.disagree()
        XCTAssertTrue(privacy.isPrompting)
        XCTAssertEqual(privacy.state.decision, .basicMode)
        XCTAssertNil(backend.read())
        privacy.agree()
        XCTAssertEqual(privacy.state.decision, .consented)
        XCTAssertEqual(screen.app.router.path, [screen.source])
        XCTAssertEqual(checker.calls, 1)
        try await checkAgain(screen, expectedOpens: 0)
    }

    func testStillDisagreeDropsPurchaseBeforeLaterConsent() async throws {
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let screen = try await basic(checker)
        let privacy = screen.app.routing.privacy
        privacy.disagree()
        privacy.stillDisagree()
        XCTAssertFalse(privacy.isPrompting)
        XCTAssertEqual(privacy.state.decision, .basicMode)
        XCTAssertTrue(screen.app.router.path.isEmpty)
        XCTAssertNil(backend.read())
        XCTAssertEqual(checker.calls, 0)
        privacy.requestFullFunction()
        privacy.agree()
        XCTAssertEqual(privacy.state.decision, .consented)
        try await checkAgain(screen, expectedOpens: 0)
    }
}

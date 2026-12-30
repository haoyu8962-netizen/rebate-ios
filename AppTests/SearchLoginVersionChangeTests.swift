@testable import Couli
import Foundation
import Login
import Router
import Search
import Trade
import Update
import XCTest

/// [AC-S1-04] 03 §4.4。原生页面可由用户主动操作，登录后的购买属于待办恢复，须用 Router 当前版本结论。
@MainActor
final class SearchLoginVersionChangeTests: SearchPurchaseLoginCase {
    private func beginRecheck(_ screen: Screen, checker: StubUpdateChecker) {
        let app = screen.app
        XCTAssertEqual(app.routing.guardState.update, .ok)
        XCTAssertEqual(checker.calls, 1)
        // 只回拨上一次成功检查的时间，不改变这笔购买的十分钟期限。走实际前台复查入口。
        let interval = Int64(UpdateGate.defaultRecheckIntervalSec + 1) * 1000
        app.update.gate.apply(result: UpdateFixtures.ok, now: app.update.clock() - interval)
        checker.outcome = nil
        screen.search.trade?.sceneChanged(active: false)
        app.routing.sceneEnteredBackground()
        app.routing.sceneBecameActive()
        screen.search.trade?.sceneChanged(active: true)
        XCTAssertEqual(checker.calls, 2)
        XCTAssertEqual(app.routing.guardState.update, .checking)
        XCTAssertEqual(app.update.ui.status, .ok)
        XCTAssertNotNil(backend.read())
        XCTAssertEqual(requests("POST", path).count, 1)
    }

    private func failRecheck(_ app: MeAppFixture, checker: StubUpdateChecker) {
        checker.deliver(.failure)
        XCTAssertEqual(app.update.ui.status, .ok)
        XCTAssertEqual(app.routing.readiness.update, .finished(.unknown))
        XCTAssertEqual(app.routing.guardState.update, .unknown)
    }

    private func nextSuccessfulCheck(_ app: MeAppFixture, checker: StubUpdateChecker) {
        let previous = checker.calls
        checker.outcome = .success(UpdateFixtures.ok)
        app.routing.sceneEnteredBackground()
        app.routing.sceneBecameActive()
        XCTAssertEqual(checker.calls, previous + 1)
        XCTAssertEqual(app.routing.guardState.update, .ok)
    }

    private func assertDropped(_ screen: Screen, checker: StubUpdateChecker) async throws {
        let app = screen.app
        XCTAssertEqual(app.routing.guardState.update, .unknown)
        XCTAssertEqual(app.router.path.last?.id, screen.source.id)
        await quietWindow(0.2)
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertFalse(app.login.purchaseLogin)
        XCTAssertNil(backend.read())
        let saved = try background(screen)
        XCTAssertNil(saved.loginPurchase)
        nextSuccessfulCheck(app, checker: checker)
        screen.search.restoration.sceneBecameActive()
        screen.search.trade?.sceneChanged(active: true)
        let page = screen.page ?? screen.search.searchPage(screen.source)
        let purchase = try XCTUnwrap(page.purchaseController)
        purchase.resumeAfterLogin()
        app.routing.launchConditionsChanged()
        await quietWindow(0.2)
        XCTAssertEqual(app.router.path.last?.id, screen.source.id)
        XCTAssertNil(purchase.loginPurchaseMark(for: .search))
        XCTAssertNil(backend.read())
        XCTAssertEqual(requests("POST", path).count, 1, "版本后来允许也不能补发旧点击")
    }

    func testNativeSearchSMSAtUnknownVersionCannotAutoReplay() async throws {
        let checker = StubUpdateChecker(.failure)
        let screen = try await guestAtLogin(update: checker)
        XCTAssertEqual(screen.app.routing.guardState.update, .unknown)
        await loginBySMS(screen.app)
        try await assertDropped(screen, checker: checker)
    }

    func testRestoredLoginLosesPermissionOnRecheckFailureDespiteOKUI() async throws {
        try await interruptedGuest()
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let app = make(account: nil, update: checker)
        let screen = try restored(app)
        await app.loadConfig()
        app.router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
        XCTAssertEqual(app.router.path.last?.route, RoutePolicy.login)
        beginRecheck(screen, checker: checker)
        failRecheck(app, checker: checker)
        await settle()
        XCTAssertFalse(app.login.purchaseLogin, "正常登录不应再被标作购买登录")
        XCTAssertNil(backend.read())
        await loginBySMS(app)
        try await assertDropped(screen, checker: checker)
    }

    func testRecheckFailureWhileRestoredPurchaseWaitsForConfigDiscardsClick() async throws {
        try await interruptedGuest()
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let app = make(update: checker)
        let screen = try restored(app)
        XCTAssertFalse(try XCTUnwrap(screen.search.trade).canBeginOnPage(screen.source.id))
        XCTAssertNotNil(screen.page?.purchaseController?.loginPurchaseMark(for: .search))
        beginRecheck(screen, checker: checker)
        failRecheck(app, checker: checker)
        await settle()
        XCTAssertNil(backend.read(), "版本已判为未知，不能继续等配置")
        await app.loadConfig()
        try await assertDropped(screen, checker: checker)
    }

    func testUnboundRecoveryCannotSkipFailureWhenNextCheckSucceedsImmediately() async throws {
        try await interruptedGuest()
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let app = make(update: checker)
        let screen = try restored(app, bind: false)
        beginRecheck(screen, checker: checker)
        failRecheck(app, checker: checker)
        // 同一主线程轮次内再检查成功，绑定页面时已经看不到中间的 unknown。
        nextSuccessfulCheck(app, checker: checker)
        let page = screen.search.searchPage(screen.source)
        await app.loadConfig()
        page.purchaseController?.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertNil(backend.read())
        XCTAssertFalse(app.login.purchaseLogin)
        XCTAssertEqual(requests("POST", path).count, 1)
    }

    func testRecheckFailureCannotClearSameOwnersLaterAttempt() async throws {
        try await interruptedGuest()
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let app = make(account: nil, update: checker)
        let screen = try restored(app, bind: false)
        beginRecheck(screen, checker: checker)
        let action = PurchasePendingKeys.action
        var newer = try XCTUnwrap(app.router.pendingAction(action))
        XCTAssertEqual(newer[PurchasePendingKeys.attempt] as? String, "1")
        newer[PurchasePendingKeys.attempt] = "2"
        XCTAssertTrue(app.router.registerAction(action, params: newer))
        let replacement = try XCTUnwrap(backend.read())
        failRecheck(app, checker: checker)
        await settle()
        XCTAssertEqual(backend.read(), replacement)
        nextSuccessfulCheck(app, checker: checker)
        let page = screen.search.searchPage(screen.source)
        await app.loadConfig()
        page.purchaseController?.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertEqual(backend.read(), replacement)
        XCTAssertNil(page.purchaseController?.loginPurchaseMark(for: .search))
        XCTAssertEqual(requests("POST", path).count, 1)
    }

    func testConfigReadyDuringRecheckWaitsThenResumesOnceOnSuccess() async throws {
        try await interruptedGuest()
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let app = make(update: checker)
        let screen = try restored(app)
        let before = try XCTUnwrap(backend.read())
        beginRecheck(screen, checker: checker)
        await app.loadConfig()
        screen.page?.purchaseController?.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertEqual(app.routing.guardState.update, .checking)
        XCTAssertEqual(backend.read(), before)
        XCTAssertEqual(requests("POST", path).count, 1)
        checker.deliver(.success(UpdateFixtures.ok))
        XCTAssertEqual(app.routing.guardState.update, .ok)
        try await assertSingleReplay(screen)
    }

    func testNativeSMSDuringRecheckWaitsThenResumesOnceOnSuccess() async throws {
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let screen = try await guestAtLogin(update: checker)
        beginRecheck(screen, checker: checker)
        await loginBySMS(screen.app)
        await quietWindow(0.2)
        XCTAssertEqual(screen.app.routing.guardState.update, .checking)
        XCTAssertEqual(requests("POST", path).count, 1)
        XCTAssertNotNil(backend.read())
        checker.deliver(.success(UpdateFixtures.ok))
        XCTAssertEqual(screen.app.routing.guardState.update, .ok)
        try await assertSingleReplay(screen)
    }
}

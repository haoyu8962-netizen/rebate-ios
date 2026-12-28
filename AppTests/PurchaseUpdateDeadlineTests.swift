import Config
@testable import Couli
import Foundation
import Privacy
import Router
import Search
import Trade
import Update
import XCTest

/// [AC-S1-04] 03 §4.4。检查先开始，后来写入的购买待办也只能等到这一轮原定的截止时间。
@MainActor
final class PurchaseUpdateDeadlineTests: SearchPurchaseLoginCase {
    private let action = PurchasePendingKeys.action

    /// 让检查时间早于闸门打开，区分从检查、闸门、首次登记和再次登记起算的四个时刻。
    private func emptyLaunch(_ checker: StubUpdateChecker) throws -> (AppRouting, Int64) {
        let environment = EnvironmentStore(defaultEnvironment: .test, defaults: defaults, registry: .init(cleaners: []))
        let store = MemoryPrivacyStore()
        store.decisionRaw = "consented"
        store.consentedVersion = "1"
        let privacy = PrivacyController(store: store, clock: { 1 }, bundledPolicyVersion: "1")
        let update = UpdateFixtures.makeUpdate(checker: checker, clock: { PendingActionStore.wallClockMillis() - 1000 })
        let routing = AppRouting(environment: environment, privacy: privacy, update: update)
        routing.shellAppeared()
        let started = try XCTUnwrap(update.checkStartedAt)
        let opened = try XCTUnwrap(routing.router.launchGatesOpenedAt)
        XCTAssertLessThan(started, opened)
        XCTAssertEqual(checker.calls, 1)
        XCTAssertEqual(routing.guardState.update, .checking)
        XCTAssertNil(backend.read())
        XCTAssertFalse(routing.router.hasPendingLaunchIntent)
        XCTAssertFalse(routing.hasWaitingLaunchAutoAction)
        XCTAssertNil(routing.scheduledLaunchRetryAt)
        return (routing, max(started, opened) + 5000)
    }

    private func checkLateRegistration(_ kind: String) async throws {
        let checker = StubUpdateChecker(nil)
        let (routing, deadline) = try emptyLaunch(checker)
        defer {
            routing.router.clearAction(action)
            checker.deliver(.failure)
        }
        let owner = UUID().uuidString
        for attempt in ["1", "2"] {
            try await Task.sleep(for: .milliseconds(25))
            XCTAssertLessThan(PendingActionStore.wallClockMillis(), deadline)
            let params = [
                "kind": kind, "link_id": "L1",
                PurchasePendingKeys.owner: owner, PurchasePendingKeys.attempt: attempt,
            ]
            XCTAssertTrue(routing.router.registerAction(action, params: params))
            // 直接检查 App 接线结果。手动调用启动协调会掩盖待办写入后漏掉的通知。
            XCTAssertEqual(routing.scheduledLaunchRetryAt, deadline, "第 \(attempt) 次登记 \(kind) 必须沿用原期限")
            let saved = try XCTUnwrap(routing.router.pendingAction(action))
            XCTAssertEqual(saved["kind"] as? String, kind)
            XCTAssertEqual(saved[PurchasePendingKeys.attempt] as? String, attempt)
            XCTAssertFalse(routing.router.hasPendingLaunchIntent)
            XCTAssertEqual(checker.calls, 1)
        }
    }

    func testLoginRegisteredDuringCheckKeepsOriginalDeadline() async throws {
        try await checkLateRegistration(PurchasePendingKeys.kindLogin)
    }

    func testAuthorizationRegisteredDuringCheckKeepsOriginalDeadline() async throws {
        try await checkLateRegistration(PurchasePendingKeys.kindAuth)
    }

    func testConsentRegisteredDuringCheckKeepsOriginalDeadline() async throws {
        try await checkLateRegistration(PurchasePendingKeys.kindConsent)
    }

    func testRejectedRegistrationDoesNotNotifyOrSchedule() throws {
        let checker = StubUpdateChecker(nil)
        let (routing, _) = try emptyLaunch(checker)
        let original = try XCTUnwrap(routing.router.onLaunchQueueChanged)
        var changes = 0
        routing.router.onLaunchQueueChanged = {
            changes += 1
            original()
        }
        defer {
            routing.router.onLaunchQueueChanged = original
            checker.deliver(.failure)
        }
        XCTAssertFalse(routing.router.registerAction(Router.openRouteAction, params: [:]))
        XCTAssertFalse(routing.router.registerAction(action, params: [
            "kind": PurchasePendingKeys.kindLogin, "nested": ["sms_code": "fixture"],
        ]))
        XCTAssertEqual(changes, 0)
        XCTAssertNil(backend.read())
        XCTAssertNil(routing.scheduledLaunchRetryAt)
        XCTAssertFalse(routing.router.hasPendingLaunchIntent)
    }

    /// 已有购买待办时走真实前台复查。登录已完成，检查器始终挂起，唯一能清掉原点击的是五秒协调。
    func testPendingLoginExpiresDuringRecheckAndLateOKCannotReplayPurchase() async throws {
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let screen = try await guestAtLogin(update: checker)
        let app = screen.app
        let purchase = try XCTUnwrap(screen.page?.purchaseController)
        XCTAssertNotNil(backend.read())
        XCTAssertNil(app.routing.scheduledLaunchRetryAt)
        let interval = Int64(UpdateGate.defaultRecheckIntervalSec + 1) * 1000
        app.update.gate.apply(result: UpdateFixtures.ok, now: app.update.clock() - interval)
        checker.outcome = nil
        screen.search.trade?.sceneChanged(active: false)
        app.routing.sceneEnteredBackground()
        app.routing.sceneBecameActive()
        screen.search.trade?.sceneChanged(active: true)
        let started = try XCTUnwrap(app.update.checkStartedAt)
        let opened = try XCTUnwrap(app.router.launchGatesOpenedAt)
        let deadline = max(started, opened) + 5000
        XCTAssertEqual(checker.calls, 2)
        XCTAssertEqual(app.routing.scheduledLaunchRetryAt, deadline)
        await loginBySMS(app)
        XCTAssertEqual(app.routing.guardState.update, .checking)
        XCTAssertEqual(app.routing.scheduledLaunchRetryAt, deadline)
        XCTAssertNotNil(backend.read())
        XCTAssertEqual(requests("POST", path).count, 1)

        await waitUntil("检查一直未回调，五秒后必须主动丢弃购买待办", timeout: 7) { self.backend.read() == nil }
        XCTAssertGreaterThanOrEqual(PendingActionStore.wallClockMillis(), deadline)
        XCTAssertEqual(app.routing.readiness.update, .checking(startedAt: started))
        XCTAssertEqual(app.routing.guardState.update, .unknown)
        XCTAssertNil(app.routing.scheduledLaunchRetryAt)
        XCTAssertNil(backend.read())
        XCTAssertEqual(requests("POST", path).count, 1)

        checker.deliver(.success(UpdateFixtures.ok))
        XCTAssertEqual(app.routing.guardState.update, .ok)
        purchase.resumeAfterLogin()
        await quietWindow(0.2)
        XCTAssertEqual(app.router.path.last?.id, screen.source.id)
        XCTAssertNil(purchase.loginPurchaseMark(for: .search))
        XCTAssertNil(backend.read())
        XCTAssertEqual(requests("POST", path).count, 1, "迟到的成功结果不得重放原购买请求")
    }
}

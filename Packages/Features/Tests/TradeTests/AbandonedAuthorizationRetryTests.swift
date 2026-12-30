import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// [AC-S1-04] 03 §4.5、BR-ID-17。原凭证的绑定与 30104 之后的新授权尝试有不同的执行条件。
@MainActor
final class AbandonedAuthorizationRetryTests: AuthorizationPurchaseCase {
    private func stoppedDuringBind(discardVersion: Bool) async throws {
        let rig = try await inFlight(.taobao)
        defer { rig.controller.leave() }
        await eventually { rig.api.pendingCount() == 1 }
        let bind = try XCTUnwrap(rig.api.index(of: TradeOperations.bindUnion))
        XCTAssertTrue(rig.controller.transactionBusy)
        if discardVersion {
            update(rig, .discard)
            update(rig, .allowed)
        } else {
            rig.controller.abandonLoginPurchase()
        }
        XCTAssertFalse(rig.controller.transactionBusy)
        XCTAssertNil(rig.pending.peek())
        XCTAssertTrue(rig.api.isValid(bind), "原绑定已提交，仍允许它返回结果")
        XCTAssertEqual(rig.api.pendingCount(), 1)
        rig.api.reply(bind, LaunchPermitFixtures.recoverable())
        await launchPermitDrain()
        XCTAssertTrue(rig.api.calls(TradeOperations.getUnionAuthUrl).isEmpty, "已放弃的购买不能重新取授权地址")
        await laterNotifications(rig)
        XCTAssertTrue(rig.api.calls(TradeOperations.getUnionAuthUrl).isEmpty)
        XCTAssertEqual(rig.api.calls(TradeOperations.bindUnion).count, 1)
        XCTAssertEqual(rig.webCode.calls, 1)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertNil(rig.controller.state.dialog)
        XCTAssertNil(rig.controller.state.toast)
        XCTAssertNil(rig.pending.peek())
        XCTAssertFalse(rig.controller.transactionBusy)
    }

    func testAbandonedPurchaseCannotFetchNewAuthURLAfterRecoverableBindError() async throws {
        try await stoppedDuringBind(discardVersion: false)
    }

    func testVersionDiscardCannotBeUndoneBeforeRecoverableBindReply() async throws {
        try await stoppedDuringBind(discardVersion: true)
    }

    func testOrdinaryBackgroundStillFetchesRecoveryURLButDoesNotRelaunch() async throws {
        let rig = LaunchPermitPurchaseRig()
        defer {
            rig.web.release()
            rig.controller.leave()
        }
        await rig.tapUntilBindInFlight()
        rig.controller.onBackground()
        let bind = try XCTUnwrap(rig.api.index(of: TradeOperations.bindUnion))
        XCTAssertTrue(rig.api.isValid(bind))
        rig.api.reply(bind, LaunchPermitFixtures.recoverable())
        await eventually { rig.api.calls(TradeOperations.getUnionAuthUrl).count == 1 }
        let refresh = try XCTUnwrap(rig.api.index(of: TradeOperations.getUnionAuthUrl))
        rig.api.reply(refresh, TradeFixtures.ok(LaunchPermitFixtures.authData("st2")))
        await eventually { rig.controller.state.dialog == LaunchPermitPurchaseRig.failed }
        rig.controller.onForeground()
        await settle()
        XCTAssertEqual(rig.web.states, ["st1"])
        XCTAssertEqual(rig.binds.count, 1)
        XCTAssertEqual(rig.opens.count, 1)
        XCTAssertEqual(rig.api.calls(TradeOperations.getUnionAuthUrl).count, 1)
        XCTAssertNil(rig.pending.peek())
    }

    func testLiveForegroundRecoveryUsesNewStateAndNewBindingKeyThenOpensOnce() async throws {
        let rig = LaunchPermitPurchaseRig()
        defer {
            rig.web.release()
            rig.controller.leave()
        }
        await rig.tapUntilBindInFlight()
        rig.reply(TradeOperations.bindUnion, 0, LaunchPermitFixtures.recoverable())
        await eventually { rig.api.calls(TradeOperations.getUnionAuthUrl).count == 1 }
        rig.reply(TradeOperations.getUnionAuthUrl, 0, TradeFixtures.ok(LaunchPermitFixtures.authData("st2")))
        await eventually { rig.web.hanging == 1 }
        XCTAssertEqual(rig.web.states, ["st1", "st2"])
        XCTAssertTrue(rig.web.finish(1, .credential(.webCode("code-2"))))
        await eventually { rig.binds.count == 2 }
        let first = try XCTUnwrap(rig.binds.first)
        let second = try XCTUnwrap(rig.binds.last)
        XCTAssertEqual(TradeFixtures.body(first)["state"] as? String, "st1")
        XCTAssertEqual(TradeFixtures.body(second)["state"] as? String, "st2")
        XCTAssertNotEqual(try XCTUnwrap(first.idempotencyKey), try XCTUnwrap(second.idempotencyKey))
        rig.reply(TradeOperations.bindUnion, 1, LaunchPermitFixtures.bound())
        await eventually { rig.opens.count == 2 }
        rig.controller.loginPurchaseUpdateChanged()
        await settle()
        XCTAssertEqual(rig.opens.map { $0.pathParams["link_id"] }, ["L1", "L1"])
        XCTAssertNotEqual(rig.opens.first?.idempotencyKey, rig.opens.last?.idempotencyKey)
        XCTAssertNil(rig.pending.peek())
    }

    func testAbandonBeforeInitialAuthorizationLaunchDoesNotStartSessionOrBind() async {
        let rig = LaunchPermitPurchaseRig()
        defer {
            rig.web.release()
            rig.controller.leave()
        }
        await rig.openAuthSheet()
        rig.controller.authorize()
        rig.controller.abandonLoginPurchase()
        await launchPermitDrain()
        XCTAssertTrue(rig.web.states.isEmpty)
        XCTAssertTrue(rig.binds.isEmpty)
        XCTAssertTrue(rig.api.calls(TradeOperations.getUnionAuthUrl).isEmpty)
        XCTAssertFalse(rig.controller.transactionBusy)
        XCTAssertNil(rig.controller.state.dialog)
        XCTAssertNil(rig.pending.peek())
    }

    /// 回调已经交付凭证，flow 的主线程任务尚未继续。只撤销外跳的资格，仍须校验原归属。
    private func deliveredCredential(changeOwner: Bool) async throws {
        let rig = LaunchPermitPurchaseRig()
        defer {
            rig.web.release()
            rig.controller.leave()
        }
        let origin = Locked("A")
        rig.controller.jumpOrigin = { origin.get() }
        await rig.tapUntilSessionHanging()
        XCTAssertTrue(rig.web.finish(0, LaunchPermitFixtures.credential))
        XCTAssertTrue(rig.binds.isEmpty)
        rig.controller.abandonLoginPurchase()
        if changeOwner {
            origin.set("B")
        }
        await launchPermitDrain()
        if changeOwner {
            XCTAssertTrue(rig.binds.isEmpty, "不能把 A 的凭证交给 B")
        } else {
            XCTAssertEqual(rig.binds.count, 1, "已交付且仍属同一会话的凭证照常提交一次")
            let bind = try XCTUnwrap(rig.api.index(of: TradeOperations.bindUnion))
            XCTAssertTrue(rig.api.isValid(bind))
            rig.api.reply(bind, LaunchPermitFixtures.recoverable())
            await launchPermitDrain()
        }
        XCTAssertEqual(rig.web.states, ["st1"])
        XCTAssertTrue(rig.api.calls(TradeOperations.getUnionAuthUrl).isEmpty)
        XCTAssertEqual(rig.opens.count, 1)
        XCTAssertNil(rig.controller.state.dialog)
        XCTAssertNil(rig.pending.peek())
        XCTAssertFalse(rig.controller.transactionBusy)
    }

    func testDeliveredCredentialStillBindsForOriginalOwnerWithoutStartingAnotherAttempt() async throws {
        try await deliveredCredential(changeOwner: false)
    }

    func testDeliveredCredentialCannotBindAfterOwnershipChanged() async throws {
        try await deliveredCredential(changeOwner: true)
    }

    private func heldConfirmation(_ flow: Flow, versionPending: Bool) async throws {
        let rig = try await inFlight(flow)
        defer { rig.controller.leave() }
        let record = try XCTUnwrap(rig.pending.peek())
        rig.pending.held = true
        if versionPending {
            update(rig, .waiting)
        }
        try await confirm(rig, flow)
        rig.controller.resumeAfterLogin()
        rig.controller.onBackground()
        rig.controller.onForeground()
        rig.controller.loginPurchaseUpdateChanged()
        await settle()
        assertAuthorizationFinished(rig, flow)
        XCTAssertTrue(rig.pending.held)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(record))
        XCTAssertEqual(rig.opens().count, 1)
        rig.pending.held = false
        rig.controller.resumeAfterLogin()
        if versionPending {
            await settle()
            XCTAssertEqual(rig.opens().count, 1, "解除暂缓仍需等版本结论")
            XCTAssertNotNil(rig.pending.peek())
            update(rig, .allowed)
        }
        try await assertResumedOnce(rig, flow)
    }

    func testPddConfirmationDuringHoldWaitsForReleaseThenOpensOnce() async throws {
        try await heldConfirmation(.pdd, versionPending: false)
    }

    func testTaobaoBindingDuringHoldWaitsForBothReleaseAndVersionThenOpensOnce() async throws {
        try await heldConfirmation(.taobao, versionPending: true)
    }
}

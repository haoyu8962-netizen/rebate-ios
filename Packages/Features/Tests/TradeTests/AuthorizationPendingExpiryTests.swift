import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// 03 §4.4、§4.5、BR-ID-10。后台已确认授权，回前台时版本仍在检查。待办过期后不会再有唤醒它的版本计时。
@MainActor
final class AuthorizationPendingExpiryTests: AuthorizationPurchaseCase {
    private func approvedNative() async throws -> PurchaseHarness {
        let rig = try await inFlight(.pdd)
        rig.controller.onBackground()
        try await confirm(rig, .pdd)
        assertAuthorizationFinished(rig, .pdd)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertTrue(rig.controller.transactionBusy)
        XCTAssertEqual(rig.pending.peek()?["kind"] as? String, PurchasePendingKeys.kindAuth)
        return rig
    }

    private func returnDuringCheck(_ rig: PurchaseHarness) {
        update(rig, .waiting)
        rig.controller.onForeground()
    }

    private func assertReleased(_ rig: PurchaseHarness) {
        XCTAssertFalse(rig.controller.transactionBusy, "已无本次待办，不能等将来某次版本通知才释放")
        XCTAssertNil(rig.controller.state.dialog)
        XCTAssertNil(rig.controller.state.toast)
    }

    func testExpiredNativeApprovalReleasesOnReturnWithoutAnotherVersionResult() async throws {
        let rig = try await approvedNative()
        defer { rig.controller.leave() }
        rig.pendingClock.now += MemoryPurchasePending.ttlMillis + 1
        returnDuringCheck(rig)
        assertReleased(rig)
        XCTAssertNil(rig.pending.peek())
        XCTAssertEqual(rig.opens().count, 1)
        await laterNotifications(rig)
        assertReleased(rig)
        XCTAssertEqual(rig.opens().count, 1)
        assertAuthorizationFinished(rig, .pdd)
    }

    func testNativeApprovalSupersededByAnotherPageReleasesWithoutDeletingReplacement() async throws {
        let rig = try await approvedNative()
        defer { rig.controller.leave() }
        var other = try XCTUnwrap(rig.pending.peek())
        other[PurchasePendingKeys.owner] = UUID().uuidString
        XCTAssertTrue(rig.pending.register(other))
        returnDuringCheck(rig)
        assertReleased(rig)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(other))
        await laterNotifications(rig)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(other))
    }

    func testNativeApprovalAtInclusiveDeadlineWaitsForVersionThenOpensOnce() async throws {
        let rig = try await approvedNative()
        defer { rig.controller.leave() }
        rig.pendingClock.now += MemoryPurchasePending.ttlMillis
        returnDuringCheck(rig)
        XCTAssertTrue(rig.controller.transactionBusy)
        XCTAssertEqual(rig.pending.peek()?["link_id"] as? String, "L1")
        XCTAssertEqual(rig.opens().count, 1)
        update(rig, .allowed)
        try await assertResumedOnce(rig, .pdd)
    }

    /// 用与原生相同的可控时钟推进网页专用待办；直接观察异步调用是否已结束，失败时不无限等待。
    private func approvedWeb(_ rig: PurchaseHarness) async throws -> Locked<PageConversionResult?> {
        let result = Locked<PageConversionResult?>(nil)
        let input = PageConversion(input: .product(key: "tb:milk", itemRef: nil), platform: "taobao", spm: "web")
        rig.controller.loginPurchasePermission = { .allowed }
        Task { @MainActor in
            let reply = await rig.controller.convertAndOpen(input, isCurrent: { true })
            result.set(reply)
        }
        await eventually { rig.api.calls(TradeOperations.convertLink).count == 1 }
        let first = try XCTUnwrap(rig.api.index(of: TradeOperations.convertLink))
        rig.api.reply(first, TradeFixtures.fail(30101, LaunchPermitFixtures.authData("st1")))
        await eventually { rig.controller.state.dialog == LaunchPermitPurchaseRig.idleSheet }
        rig.controller.authorize()
        await eventually { rig.api.calls(TradeOperations.bindUnion).count == 1 }
        rig.controller.onBackground()
        try await confirm(rig, .taobao)
        assertAuthorizationFinished(rig, .taobao)
        XCTAssertTrue(rig.controller.isPageConversion)
        XCTAssertTrue(rig.controller.transactionBusy)
        let record = try XCTUnwrap(rig.pending.peek())
        XCTAssertEqual(record["kind"] as? String, PurchasePendingKeys.kindAuth)
        XCTAssertNil(record["link_id"], "网页转链的授权待办没有购买 link")
        XCTAssertNil(result.get())
        return result
    }

    private enum LostRecord { case expired, cleared, replaced }

    private func lostWebApproval(_ reason: LostRecord) async throws {
        let rig = PurchaseHarness()
        defer { rig.controller.leave() }
        let result = try await approvedWeb(rig)
        var expected: String?
        switch reason {
        case .expired:
            rig.pendingClock.now += MemoryPurchasePending.ttlMillis + 1
        case .cleared:
            rig.pending.clear()
        case .replaced:
            var next = try XCTUnwrap(rig.pending.peek())
            XCTAssertEqual(next[PurchasePendingKeys.attempt] as? String, "1")
            next[PurchasePendingKeys.attempt] = "2"
            XCTAssertTrue(rig.pending.register(next))
            expected = TJSON.encode(next)
        }
        returnDuringCheck(rig)
        assertReleased(rig)
        await settle()
        XCTAssertEqual(result.get(), .failed, "版本没有返回时网页也应已收到结果")
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), expected)
        XCTAssertEqual(rig.api.calls(TradeOperations.convertLink).count, 1)
        await laterNotifications(rig)
        rig.controller.loginPurchaseUpdateChanged()
        XCTAssertEqual(result.get(), .failed)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), expected)
        XCTAssertEqual(rig.api.calls(TradeOperations.convertLink).count, 1)
        XCTAssertTrue(rig.opens().isEmpty)
        assertAuthorizationFinished(rig, .taobao)
        assertReleased(rig)
    }

    func testExpiredWebApprovalFinishesWhileVersionIsStillChecking() async throws {
        try await lostWebApproval(.expired)
    }

    func testClearedWebApprovalFinishesWhileVersionIsStillChecking() async throws {
        try await lostWebApproval(.cleared)
    }

    func testSupersededWebApprovalCannotDeleteSameOwnersNewerAttempt() async throws {
        try await lostWebApproval(.replaced)
    }

    func testLiveWebApprovalWaitsForVersionThenConvertsOnceWithOriginalBody() async throws {
        let rig = PurchaseHarness()
        defer { rig.controller.leave() }
        let result = try await approvedWeb(rig)
        rig.pendingClock.now += MemoryPurchasePending.ttlMillis - 1
        returnDuringCheck(rig)
        await settle()
        XCTAssertTrue(rig.controller.transactionBusy)
        XCTAssertNotNil(rig.pending.peek())
        XCTAssertNil(result.get())
        let operation = TradeOperations.convertLink
        XCTAssertEqual(rig.api.calls(operation).count, 1)
        update(rig, .allowed)
        await eventually { rig.api.calls(operation).count == 2 }
        let first = try XCTUnwrap(rig.api.calls(operation).first)
        let second = try XCTUnwrap(rig.api.calls(operation).last)
        XCTAssertEqual(first.body, second.body)
        XCTAssertNotEqual(try XCTUnwrap(first.idempotencyKey), try XCTUnwrap(second.idempotencyKey))
        let index = try XCTUnwrap(rig.api.index(of: operation, nth: 1))
        rig.api.reply(index, TradeFixtures.ok(TradeFixtures.open(extra: ["link_id": "converted"])))
        await eventually { result.get() != nil }
        XCTAssertEqual(result.get(), .jump(jumped: false, step: "scheme"))
        await laterNotifications(rig)
        XCTAssertEqual(rig.api.calls(operation).count, 2)
        XCTAssertEqual(rig.api.calls(TradeOperations.bindUnion).count, 1)
        XCTAssertTrue(rig.opens().isEmpty)
        XCTAssertNil(rig.pending.peek())
        XCTAssertFalse(rig.controller.transactionBusy)
    }
}

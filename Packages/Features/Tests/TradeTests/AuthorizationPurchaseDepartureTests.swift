import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// [AC-S1-04] 03 §4.4、§4.5。页面仍在栈内，用户主动离开或换卡才撤销自动购买。普通后台仍可恢复。
@MainActor
final class AuthorizationPurchaseDepartureTests: AuthorizationPurchaseCase {
    func testLeavingDuringPddQueryIgnoresLateActiveEvenAfterForeground() async throws {
        let rig = try await inFlight(.pdd)
        defer { rig.controller.leave() }
        rig.controller.abandonLoginPurchase()
        rig.controller.onBackground()
        XCTAssertNil(rig.pending.peek())
        try await confirm(rig, .pdd)
        await laterNotifications(rig)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertNil(rig.pending.peek())
        assertAuthorizationFinished(rig, .pdd)
    }

    func testLeavingAfterBackgroundConfirmationCancelsQueuedPurchase() async throws {
        let rig = try await inFlight(.pdd)
        defer { rig.controller.leave() }
        rig.controller.onBackground()
        try await confirm(rig, .pdd)
        assertAuthorizationFinished(rig, .pdd)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertEqual(rig.pending.peek()?["link_id"] as? String, "L1")
        rig.controller.abandonLoginPurchase()
        XCTAssertNil(rig.pending.peek())
        rig.controller.onForeground()
        await laterNotifications(rig)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertNil(rig.pending.peek())
    }

    func testChangingSearchAfterBindingCancelsWhileVersionIsPending() async throws {
        let rig = try await inFlight(.taobao)
        defer { rig.controller.leave() }
        update(rig, .waiting)
        try await confirm(rig, .taobao)
        assertAuthorizationFinished(rig, .taobao)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertNotNil(rig.pending.peek())
        rig.controller.abandonLoginPurchase()
        XCTAssertNil(rig.pending.peek())
        await laterNotifications(rig)
        XCTAssertEqual(rig.opens().count, 1)
        assertAuthorizationFinished(rig, .taobao)
    }

    func testDiscardWhileQueryInFlightCannotClearAnotherPagesMatchingProduct() async throws {
        let rig = try await inFlight(.pdd)
        defer { rig.controller.leave() }
        update(rig, .waiting)
        var replacement = try XCTUnwrap(rig.pending.peek())
        replacement[PurchasePendingKeys.owner] = UUID().uuidString
        XCTAssertTrue(rig.pending.register(replacement))
        update(rig, .discard)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(replacement))
        try await confirm(rig, .pdd)
        await laterNotifications(rig)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(replacement))
    }

    func testDiscardAfterBindingCannotClearSameOwnersNewerAttempt() async throws {
        let rig = try await inFlight(.taobao)
        defer { rig.controller.leave() }
        update(rig, .waiting)
        let original = try XCTUnwrap(rig.pending.peek())
        try await confirm(rig, .taobao)
        XCTAssertEqual(rig.opens().count, 1)
        var replacement = original
        XCTAssertEqual(original[PurchasePendingKeys.attempt] as? String, "1")
        replacement[PurchasePendingKeys.attempt] = "2"
        XCTAssertTrue(rig.pending.register(replacement))
        update(rig, .discard)
        await laterNotifications(rig)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(replacement))
    }

    func testNewClickDuringVersionWaitCannotBeReplacedByOldApprovedPurchase() async throws {
        let rig = try await inFlight(.pdd)
        defer { rig.controller.leave() }
        update(rig, .waiting)
        try await confirm(rig, .pdd)
        XCTAssertEqual(rig.opens().count, 1)
        rig.env.card = TradeFixtures.card(link: "L2", key: "pdd:tea", platform: "pdd")
        rig.controller.buy(rig.env.card, spm: nil)
        await eventually { rig.opens().count >= 2 }
        XCTAssertEqual(rig.opens().map { $0.pathParams["link_id"] }, ["L1", "L2"])
        await laterNotifications(rig)
        XCTAssertEqual(rig.opens().map { $0.pathParams["link_id"] }, ["L1", "L2"])
        XCTAssertNil(rig.pending.peek())
    }

    func testVersionResultCannotConvertFailedPddQueryIntoPurchaseOrDecline() async throws {
        let rig = try await inFlight(.pdd)
        defer { rig.controller.leave() }
        update(rig, .waiting)
        let index = try XCTUnwrap(rig.api.index(of: TradeOperations.listUnionBindings))
        rig.api.reply(index, TradeFixtures.fail(42901, disableMillis: 10000))
        await eventually { rig.controller.state.dialog != nil }
        let dialog = try XCTUnwrap(rig.controller.state.dialog)
        XCTAssertEqual(
            dialog,
            .authCheckFailed(platform: "pdd", textKey: "error.42901", traceId: nil, afterBind: false)
        )
        await laterNotifications(rig)
        XCTAssertEqual(rig.controller.state.dialog, dialog)
        XCTAssertTrue(rig.controller.state.rateLimited)
        XCTAssertEqual(rig.api.calls(TradeOperations.listUnionBindings).count, 1)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertEqual(rig.pending.peek()?["kind"] as? String, PurchasePendingKeys.kindAuth)
    }
}

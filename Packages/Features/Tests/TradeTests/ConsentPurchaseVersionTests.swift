import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// [AC-S1-04] 03 §4.4、BR-ID-10。基本模式不查版本。用户同意前仍是手动请求，真正同意后才进入恢复。
@MainActor
final class ConsentPurchaseVersionTests: AuthorizationPurchaseCase {
    private func requestingConsent() throws -> PurchaseHarness {
        let rig = PurchaseHarness()
        rig.env.isBasic = true
        rig.controller.loginPurchasePermission = { .discard }
        rig.controller.buy(rig.env.card, spm: "ProductDetail.bottom.buy")
        XCTAssertEqual(rig.env.consentRequests, 1)
        let pending = try XCTUnwrap(rig.pending.peek())
        XCTAssertEqual(pending["kind"] as? String, PurchasePendingKeys.kindConsent)
        XCTAssertEqual(pending["link_id"] as? String, "L1")
        XCTAssertNil(pending["idempotency_key"])
        XCTAssertTrue(rig.opens().isEmpty)
        return rig
    }

    private func consentWhileChecking(_ rig: PurchaseHarness) {
        rig.env.isBasic = false
        rig.pending.stepDone()
        update(rig, .waiting)
        rig.controller.resumeAfterConsent()
    }

    private func assertNeverReplayed(_ rig: PurchaseHarness) async {
        update(rig, .allowed)
        rig.controller.resumeAfterConsent()
        await laterNotifications(rig)
        XCTAssertTrue(rig.opens().isEmpty)
        XCTAssertNil(rig.pending.peek())
        XCTAssertEqual(rig.env.consentRequests, 1)
    }

    func testBasicModeUnknownDoesNotDropClickWhileConsentPromptIsOpen() async throws {
        let rig = try requestingConsent()
        defer { rig.controller.leave() }
        let before = try XCTUnwrap(rig.pending.peek())
        update(rig, .discard)
        rig.controller.onBackground()
        rig.controller.onForeground()
        update(rig, .discard)
        await settle()
        XCTAssertTrue(rig.opens().isEmpty)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(before))
        XCTAssertEqual(rig.env.consentRequests, 1)
        rig.env.isBasic = false
        rig.pending.stepDone()
        rig.controller.loginPurchasePermission = { .allowed }
        rig.controller.resumeAfterConsent()
        await eventually { rig.opens().count == 1 }
        XCTAssertEqual(rig.opens().first?.pathParams["link_id"], "L1")
        XCTAssertNil(rig.pending.peek())
    }

    func testConsentDuringVersionCheckResumesOriginalQuoteAndLinkExactlyOnce() async throws {
        let rig = try requestingConsent()
        defer { rig.controller.leave() }
        let before = try XCTUnwrap(rig.pending.peek())
        rig.env.card = TradeFixtures.card(link: "L2", rebate: (0, 0), basis: "no_rebate")
        consentWhileChecking(rig)
        rig.controller.resumeAfterConsent()
        update(rig, .waiting)
        await settle()
        XCTAssertTrue(rig.opens().isEmpty)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(before))
        update(rig, .allowed)
        await eventually { rig.opens().count == 1 }
        let request = try XCTUnwrap(rig.opens().first)
        XCTAssertEqual(request.pathParams["link_id"], "L1")
        XCTAssertNotNil(request.idempotencyKey)
        XCTAssertNil(rig.pending.peek())
        rig.replyOpen(
            0, TradeFixtures.ok(TradeFixtures.open(extra: ["new_rebate_min_fen": 0, "new_rebate_max_fen": 0]))
        )
        await eventually { rig.ports.launched.count == 1 }
        XCTAssertEqual(TJSON.fen(rig.controller.cardBeforeResponse["rebate_max_fen"]), 234)
        XCTAssertEqual(rig.controller.cardBeforeResponse["link_id"] as? String, "L1")
        rig.controller.resumeAfterConsent()
        await laterNotifications(rig)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertEqual(rig.ports.launched.count, 1)
    }

    func testAlreadyUnknownAtConsentCannotWaitForLaterSuccessfulCheck() async throws {
        let rig = try requestingConsent()
        defer { rig.controller.leave() }
        rig.env.isBasic = false
        rig.pending.stepDone()
        // 检查已失败，版本从基本模式的 unknown 到同意后的 unknown，没有额外状态通知。
        rig.controller.resumeAfterConsent()
        await settle()
        XCTAssertTrue(rig.opens().isEmpty)
        XCTAssertNil(rig.pending.peek())
        await assertNeverReplayed(rig)
    }

    func testVersionFailureAfterConsentDropsBackgroundPurchaseBeforeReturn() async throws {
        let rig = try requestingConsent()
        defer { rig.controller.leave() }
        rig.controller.onBackground()
        consentWhileChecking(rig)
        XCTAssertNotNil(rig.pending.peek())
        update(rig, .discard)
        XCTAssertNil(rig.pending.peek())
        update(rig, .allowed)
        rig.controller.onForeground()
        await assertNeverReplayed(rig)
    }

    func testRefusalClearedByRouterCannotReviveOnLaterConsent() async throws {
        let rig = try requestingConsent()
        defer { rig.controller.leave() }
        // AppRouting.privacyAction(.disagree) → Router.consentResolved(granted: false) 删除记录。
        rig.pending.clear()
        update(rig, .discard)
        rig.env.isBasic = false
        await assertNeverReplayed(rig)
    }

    func testConsentVersionFailurePreservesAnotherPagesPendingPurchase() async throws {
        let rig = try requestingConsent()
        defer { rig.controller.leave() }
        var other = try XCTUnwrap(rig.pending.peek())
        consentWhileChecking(rig)
        other[PurchasePendingKeys.owner] = UUID().uuidString
        XCTAssertTrue(rig.pending.register(other))
        update(rig, .discard)
        update(rig, .allowed)
        rig.controller.resumeAfterConsent()
        await laterNotifications(rig)
        XCTAssertTrue(rig.opens().isEmpty)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(other))
    }
}

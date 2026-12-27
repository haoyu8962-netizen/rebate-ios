import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// AC-S1-04。模拟原执行器在登录页停留时被系统回收。仅本机替身，不执行真实购买或外跳。
@MainActor
final class ColdLoginPurchaseTests: XCTestCase {
    private let spm = "ProductDetail.bottom.buy"
    private let detail = LoginPurchasePage.detail(platform: "taobao", productKey: "tb:milk")
    private let loggedIn = RequestOwnership(account: "user", generation: 11, epoch: 0)

    private func interrupted() async throws -> PurchaseHarness {
        let old = PurchaseHarness()
        old.env.isLoggedIn = false
        old.controller.buy(old.env.card, spm: spm)
        await eventually { old.opens().count == 1 }
        old.replyOpen(0, TradeFixtures.fail(10001))
        await eventually { old.env.opened.last?.0 == "Login" }
        old.controller.onBackground()
        XCTAssertEqual(old.pending.peek()?["kind"] as? String, "login")
        return old
    }

    private func restart(
        _ old: PurchaseHarness, after seconds: Int64,
        from page: LoginPurchasePage? = nil, allowed: @escaping @MainActor () -> Bool = { true }
    ) throws -> PurchaseHarness {
        let fresh = PurchaseHarness()
        let params = try XCTUnwrap(old.pending.peek())
        fresh.pendingClock.now = old.pendingClock.now
        XCTAssertTrue(fresh.pending.register(params))
        fresh.pendingClock.now += seconds * 1000
        XCTAssertTrue(fresh.env.isLoggedIn)
        let owner = loggedIn
        fresh.env.statuses["taobao"] = "on"
        fresh.controller.jumpOrigin = { "slot-2" }
        fresh.controller.jumpSource = { JumpSource(origin: "slot-2", request: owner) }
        fresh.controller.requestCurrent = { $0 == owner }
        let marker = try XCTUnwrap(old.controller.loginPurchaseMark(for: detail))
        let data = try JSONEncoder().encode(marker)
        let decoded = try JSONDecoder().decode(LoginPurchaseMark.self, from: data)
        fresh.controller.restoreLoginPurchase(decoded, for: page ?? detail, allowed: allowed)
        return fresh
    }

    func testRestoredSourceWithCompletedLoginReplaysOnceAt600Seconds() async throws {
        let old = try await interrupted()
        let fresh = try restart(old, after: 600)
        fresh.controller.resumeAfterLogin()
        fresh.controller.onForeground()
        await settle()
        XCTAssertEqual(fresh.opens().count, 1)
        XCTAssertNil(fresh.pending.peek())
        let original = try XCTUnwrap(old.opens().first)
        let request = try XCTUnwrap(fresh.opens().first)
        XCTAssertEqual(request.body, original.body)
        XCTAssertEqual(request.pathParams, original.pathParams)
        XCTAssertEqual(request.idempotencyKey, original.idempotencyKey)
        fresh.replyOpen(0, TradeFixtures.fail(50305))
        fresh.controller.resumeAfterLogin()
        await settle()
        XCTAssertEqual(fresh.opens().count, 1)
    }

    func testNoReplayAt601Seconds() async throws {
        let old = try await interrupted()
        let fresh = try restart(old, after: 601)
        fresh.controller.resumeAfterLogin()
        fresh.controller.onForeground()
        await settle()
        XCTAssertTrue(fresh.opens().isEmpty)
        XCTAssertNil(fresh.pending.peek())
    }

    func testHeldGuestAndBasicModeWaitForExplicitReleaseInForeground() async throws {
        let fresh = try await restart(interrupted(), after: 3)
        fresh.env.isLoggedIn = false
        fresh.controller.resumeAfterLogin()
        fresh.env.isLoggedIn = true
        fresh.pending.held = true
        fresh.controller.resumeAfterLogin()
        fresh.pending.held = false
        fresh.env.isBasic = true
        fresh.controller.resumeAfterLogin()
        fresh.env.isBasic = false
        fresh.controller.onBackground()
        fresh.controller.resumeAfterLogin()
        await settle()
        XCTAssertNotNil(fresh.pending.peek())
        XCTAssertTrue(fresh.opens().isEmpty)
        fresh.controller.onForeground()
        fresh.controller.resumeAfterLogin()
        await eventually { fresh.opens().count == 1 }
        XCTAssertNil(fresh.pending.peek())
        fresh.replyOpen(0, TradeFixtures.fail(50305))
    }

    func testNewSignedInSessionBeforeResumeCannotReuseThePreviousPage() async throws {
        let fresh = try await restart(interrupted(), after: 5)
        let other = RequestOwnership(account: "other", generation: 13, epoch: 0)
        fresh.controller.jumpOrigin = { "slot-other" }
        fresh.controller.jumpSource = { JumpSource(origin: "slot-other", request: other) }
        fresh.controller.requestCurrent = { $0 == other }
        fresh.controller.sessionChanged()
        fresh.controller.resumeAfterLogin()
        await settle()
        XCTAssertTrue(fresh.opens().isEmpty)
        XCTAssertNil(fresh.pending.peek())
    }

    func testUnrelatedPageCannotRestoreOrClearOriginal() async throws {
        let old = try await interrupted()
        for page in [LoginPurchasePage.search, .detail(platform: "jd", productKey: "tb:milk"),
                     .detail(platform: "taobao", productKey: "tb:other")] {
            let fresh = try restart(old, after: 3, from: page)
            fresh.controller.leave()
            fresh.controller.resumeAfterLogin()
            await settle()
            XCTAssertTrue(fresh.opens().isEmpty)
            XCTAssertNotNil(fresh.pending.peek())
        }
    }

    func testNewerPendingOnSameItemIsPreservedAfterNavigation() async throws {
        let fresh = try await restart(interrupted(), after: 3)
        var next = try XCTUnwrap(fresh.pending.peek())
        next["attempt"] = "2"
        next["idempotency_key"] = "key-2"
        XCTAssertTrue(fresh.pending.register(next))
        fresh.controller.resumeAfterLogin()
        fresh.controller.leave()
        await settle()
        XCTAssertTrue(fresh.opens().isEmpty)
        XCTAssertEqual(fresh.pending.peek()?["idempotency_key"] as? String, "key-2")
    }

    func testRechecksConfigAndProductAgainAtExpiry() async throws {
        let fresh = try await restart(interrupted(), after: 599)
        fresh.env.statuses["taobao"] = nil
        fresh.controller.resumeAfterLogin()
        fresh.env.statuses["taobao"] = "maintenance"
        fresh.controller.resumeAfterLogin()
        fresh.env.statuses["taobao"] = "on"
        fresh.controller.productCurrent = { _ in false }
        fresh.controller.resumeAfterLogin()
        fresh.controller.productCurrent = { _ in true }
        fresh.controller.canStartPurchase = { false }
        fresh.controller.resumeAfterLogin()
        XCTAssertNotNil(fresh.pending.peek())
        fresh.pendingClock.now += 2000
        fresh.controller.canStartPurchase = { true }
        fresh.controller.resumeAfterLogin()
        await settle()
        XCTAssertTrue(fresh.opens().isEmpty)
        XCTAssertNil(fresh.pending.peek())
    }

    /// BR-PRICE-13 D-30：改价仍确认，复核零返利不再另加弹窗或抹掉上次展示值。
    func testReopeningStillRequiresPriceConfirmationAndKeepsPriorRebate() async throws {
        let fresh = try await restart(interrupted(), after: 30)
        fresh.ports.installedValue = "true"
        fresh.controller.resumeAfterLogin()
        await eventually { fresh.opens().count == 1 }
        XCTAssertEqual(fresh.controller.current?.installed, "unknown")
        XCTAssertEqual(fresh.controller.current?.key, "key-1")
        let changed = TradeFixtures.open(extra: [
            "price_changed": true, "new_final_price_fen": 4990, "new_link_id": "L2",
            "new_rebate_min_fen": 0, "new_rebate_max_fen": 0,
        ])
        fresh.replyOpen(0, TradeFixtures.ok(changed))
        await eventually { fresh.controller.state.dialog != nil }
        XCTAssertEqual(fresh.controller.state.dialog, .confirmPrice(
            oldFen: 4678, newFen: 4990, rebateGone: false, coupon: false
        ))
        XCTAssertEqual(TJSON.fen(fresh.controller.state.card?["rebate_max_fen"]), 234)
        XCTAssertTrue(fresh.ports.launched.isEmpty)
        XCTAssertTrue(fresh.ports.browsed.isEmpty)
    }

    func testNewClickTakesPrecedenceWithoutOpeningOldLink() async throws {
        let fresh = try await restart(interrupted(), after: 60)
        fresh.controller.buy(TradeFixtures.card(link: "new"), spm: spm)
        fresh.controller.resumeAfterLogin()
        await eventually { fresh.opens().count == 1 }
        XCTAssertEqual(fresh.opens().first?.pathParams["link_id"], "new")
        XCTAssertNil(fresh.pending.peek())
        fresh.replyOpen(0, TradeFixtures.fail(50305))
    }

    func testMissingOrCorruptQuoteDoesNotSkipConfirmation() async throws {
        let old = try await interrupted()
        for field in ["price_fen", "rebate_max_fen", "installed", "spm"] {
            let fresh = try restart(old, after: 2)
            var record = try XCTUnwrap(fresh.pending.peek())
            var quote = try XCTUnwrap(record[LoginPurchaseQuote.field] as? TradeObject)
            quote[field] = nil
            record[LoginPurchaseQuote.field] = quote
            fresh.pending.register(record)
            fresh.controller.resumeAfterLogin()
            await settle()
            XCTAssertTrue(fresh.opens().isEmpty)
        }
    }
}

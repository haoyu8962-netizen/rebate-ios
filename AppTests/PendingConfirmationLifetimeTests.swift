@testable import Couli
import CouliNetwork
import Foundation
import Router
import Wallet
import WalletCore
import XCTest

final class PendingConfirmationLifetimeTests: WalletFlowTestCase {
    /// #24 test-change：同一个未决请求可能重开二次确认，旧确认、旧取消、原卡片确认都不能越过当前选择。
    func testStaleCancelCannotCloseReopenedAbandonPrompt() async throws {
        let fixture = make()
        let controller = try await withdraw(fixture)
        try await enterPending(controller)
        let flow = controller.flow
        let pending = flowActions(flow)
        pending.askAbandon()
        let old = flowActions(flow)
        old.cancelAbandon()
        XCTAssertNil(flow.state.abandonConfirmKey)
        pending.askAbandon()
        old.cancelAbandon()
        XCTAssertNotNil(flow.state.abandonConfirmKey)
        XCTAssertEqual(flow.state.abandonConfirmKey, flow.state.pending?.key)
        XCTAssertTrue(WalletStubProtocol.requests("POST", "/v1/idempotency-keys/abandon").isEmpty)
        XCTAssertEqual(posts.count, 1)
    }

    func testStaleAbandonCannotSendForReopenedSamePendingKey() async throws {
        let fixture = make()
        let controller = try await withdraw(fixture)
        try await enterPending(controller)
        let flow = controller.flow
        let pending = flowActions(flow)
        pending.askAbandon()
        let old = flowActions(flow)
        old.cancelAbandon()
        pending.askAbandon()
        let current = flowActions(flow)
        script.ok("POST /v1/idempotency-keys/abandon", #"{"outcome":"abandoned","original":null}"#)
        old.abandon()
        await settle()
        XCTAssertNotNil(flow.state.abandonConfirmKey, "上个确认框的按钮已作废")
        XCTAssertTrue(WalletStubProtocol.requests("POST", "/v1/idempotency-keys/abandon").isEmpty)
        current.abandon()
        current.abandon()
        await waitUntil { flow.state.pending == nil }
        XCTAssertEqual(WalletStubProtocol.requests("POST", "/v1/idempotency-keys/abandon").count, 1)
        XCTAssertEqual(posts.count, 1)
    }

    func testPendingCardCannotConfirmWhileAbandonPromptOpen() async throws {
        let fixture = make()
        let controller = try await withdraw(fixture)
        try await enterPending(controller)
        let flow = controller.flow
        let pending = flowActions(flow)
        pending.askAbandon()
        let current = flowActions(flow)
        pending.confirm()
        await settle()
        XCTAssertEqual(posts.count, 1)
        XCTAssertNotNil(flow.state.abandonConfirmKey)
        current.cancelAbandon()
        XCTAssertNil(flow.state.abandonConfirmKey)
        XCTAssertNotNil(flow.state.pending)
    }
}

extension PendingConfirmationLifetimeTests {
    func testPayoutPreservesMaskedSummaryAndRejectsExpiredAbandonActions() async throws {
        script.ok("GET /v1/me/payout-account", "{}")
        script.on("PUT /v1/me/payout-account", .disconnect)
        let fixture = make()
        let controller = try await payout(fixture)
        let flow = controller.flow
        fixture.wallet.deps.tokens.put(action: "payout_account_change", account: "user-a", token: "t", expireAtMs: .max)
        func form() -> PayoutActions {
            PayoutActions.make(controller, controller.state, risk: flow.state.riskDialog?.id)
        }
        form().logon("13800135678")
        form().payee("测试三")
        form().save()
        await waitUntil { flow.state.pending != nil }
        let pending = try XCTUnwrap(flow.state.pending)
        let account = try XCTUnwrap(PayoutPendingSummary.decode(pending.summary))
        XCTAssertEqual(account.account, "138****5678")
        XCTAssertEqual(account.payee, "**三")
        let card = flowActions(flow)
        card.askAbandon()
        let stale = flowActions(flow)
        stale.cancelAbandon()
        card.askAbandon()
        let current = flowActions(flow)
        card.confirm()
        stale.cancelAbandon()
        stale.abandon()
        await settle()
        XCTAssertEqual(flow.state.abandonConfirmKey, pending.key)
        XCTAssertEqual(flow.state.pending, pending)
        XCTAssertEqual(WalletStubProtocol.requests("PUT", "/v1/me/payout-account").count, 1)
        XCTAssertTrue(WalletStubProtocol.requests("POST", "/v1/idempotency-keys/abandon").isEmpty)
        current.abandon()
        current.abandon()
        await waitUntil { flow.state.pending == nil }
        let posts = WalletStubProtocol.requests("POST", "/v1/idempotency-keys/abandon")
        XCTAssertEqual(posts.count, 1)
        XCTAssertEqual(posts.first?.json["action"] as? String, "payout_account_change")
        XCTAssertEqual(posts.first?.json["idempotency_key"] as? String, pending.key)
    }
}

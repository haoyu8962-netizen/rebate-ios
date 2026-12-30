import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// [AC-S1-04] 03 §4.5。主动离开结束旧操作，授权结果不能夺回后续操作的弹层或购买资格。
@MainActor
final class AuthorizationReleaseTests: AuthorizationPurchaseCase {
    private func suspended(_ flow: Flow) async throws -> (PurchaseHarness, Int) {
        let rig = try await inFlight(flow)
        await eventually { rig.api.pendingCount() == 1 }
        let index = try XCTUnwrap(rig.api.index(of: flow.operation))
        XCTAssertTrue(rig.api.isValid(index))
        XCTAssertTrue(rig.controller.transactionBusy)
        return (rig, index)
    }

    private func abandon(_ rig: PurchaseHarness) {
        rig.controller.abandonLoginPurchase()
        XCTAssertFalse(rig.controller.transactionBusy, "主动离开须立即释放购买入口，不能等授权请求返回")
        XCTAssertNil(rig.controller.state.dialog)
        XCTAssertNil(rig.pending.peek())
        XCTAssertFalse(rig.controller.isLeft, "用户仍可能在同一搜索页面换词或换卡")
    }

    private func assertReleased(_ rig: PurchaseHarness) {
        XCTAssertFalse(rig.controller.transactionBusy)
        XCTAssertNil(rig.controller.pendingAuthCode)
        XCTAssertNil(rig.controller.state.dialog)
        XCTAssertNil(rig.controller.state.toast)
        XCTAssertFalse(rig.controller.state.rateLimited)
        XCTAssertEqual(rig.opens().map { $0.pathParams["link_id"] }, ["L1"])
        XCTAssertTrue(rig.api.calls(TradeOperations.openProductShop).isEmpty)
    }

    private func lateQuery(_ result: ApiResult, queuedBeforeDeparture: Bool) async throws {
        let (rig, query) = try await suspended(.pdd)
        defer { rig.controller.leave() }
        var newer = try XCTUnwrap(rig.pending.peek())
        newer[PurchasePendingKeys.attempt] = "2"
        newer["link_id"] = "L2"
        newer["product_key"] = "pdd:tea"
        // 同一轮内先回包时，旧查询已取得真实结果，主线程尚未处理；取消传输也不能代替作废回调。
        if queuedBeforeDeparture {
            rig.api.reply(query, result)
        }
        abandon(rig)
        XCTAssertTrue(rig.pending.register(newer))
        if !queuedBeforeDeparture {
            rig.api.reply(query, result)
        }
        await settle()
        assertReleased(rig)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(newer))
        await laterNotifications(rig)
        assertReleased(rig)
        XCTAssertEqual(rig.api.calls(TradeOperations.listUnionBindings).count, 1)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(newer))
    }

    func testLateUnboundPddResultCannotOfferDeclinedPurchaseOnReturn() async throws {
        try await lateQuery(TradeFixtures.ok(["items": []]), queuedBeforeDeparture: false)
    }

    func testQueuedPddRateLimitCannotDisableTheNextPurchaseOrShowOldDialog() async throws {
        try await lateQuery(TradeFixtures.fail(42901, disableMillis: 10000), queuedBeforeDeparture: true)
    }

    func testQueuedPddServerFailureCannotShowRetryOrClearNewPending() async throws {
        try await lateQuery(TradeFixtures.fail(50001), queuedBeforeDeparture: true)
    }

    func testNewCardCanStartBeforeAbandonedPddQueryReturnsAndKeepsItsOwnPrompt() async throws {
        let (rig, query) = try await suspended(.pdd)
        defer { rig.controller.leave() }
        abandon(rig)
        rig.env.card = TradeFixtures.card(link: "L2", key: "tb:tea")
        rig.controller.buy(rig.env.card, spm: nil)
        await eventually { rig.opens().count == 2 }
        XCTAssertEqual(rig.opens().map { $0.pathParams["link_id"] }, ["L1", "L2"])
        XCTAssertNotEqual(rig.opens().first?.idempotencyKey, rig.opens().last?.idempotencyKey)
        rig.replyOpen(1, TradeFixtures.fail(30101, [
            "auth_url": "https://oauth.test/a?state=st2", "state": "st2", "auth_methods": ["web_code"],
        ]))
        await eventually { rig.controller.state.dialog == .authSheet(platform: "taobao", busy: false) }
        let newer = try XCTUnwrap(rig.pending.peek())
        XCTAssertEqual(newer["link_id"] as? String, "L2")
        rig.api.reply(query, TradeFixtures.fail(42901, disableMillis: 10000))
        await settle()
        XCTAssertTrue(rig.controller.transactionBusy, "新卡片正在等用户授权")
        XCTAssertEqual(rig.controller.state.dialog, .authSheet(platform: "taobao", busy: false))
        XCTAssertEqual(rig.controller.pendingAuthCode, 30101)
        XCTAssertFalse(rig.controller.state.rateLimited)
        XCTAssertNil(rig.controller.state.toast)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(newer))
        XCTAssertEqual(rig.opens().count, 2)
    }

    func testLeavingDuringTaobaoBindReleasesPurchaseButLetsBindingFinish() async throws {
        let (rig, bind) = try await suspended(.taobao)
        defer { rig.controller.leave() }
        XCTAssertEqual(rig.controller.state.dialog, .authSheet(platform: "taobao", busy: true))
        abandon(rig)
        rig.controller.onBackground()
        await settle()
        XCTAssertTrue(rig.api.isValid(bind), "已提交的凭证仍由绑定请求处理")
        XCTAssertEqual(rig.api.pendingCount(), 1)
        XCTAssertFalse(rig.controller.transactionBusy)
        try await confirm(rig, .taobao)
        XCTAssertEqual(rig.api.pendingCount(), 0)
        rig.controller.onForeground()
        await laterNotifications(rig)
        assertReleased(rig)
        assertAuthorizationFinished(rig, .taobao)
        XCTAssertNil(rig.pending.peek())
    }

    func testLeavingAfterPddConfirmedInBackgroundReleasesDeferredPurchaseImmediately() async throws {
        let (rig, _) = try await suspended(.pdd)
        defer { rig.controller.leave() }
        rig.controller.onBackground()
        try await confirm(rig, .pdd)
        XCTAssertTrue(rig.controller.transactionBusy)
        XCTAssertNotNil(rig.pending.peek())
        abandon(rig)
        rig.controller.onForeground()
        await laterNotifications(rig)
        assertReleased(rig)
        XCTAssertNil(rig.pending.peek())
    }

    func testOrdinaryBackgroundKeepsPddPurchaseBusyAndResumesOnceWhenVisible() async throws {
        let (rig, _) = try await suspended(.pdd)
        defer { rig.controller.leave() }
        rig.controller.onBackground()
        XCTAssertTrue(rig.controller.transactionBusy)
        try await confirm(rig, .pdd)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertTrue(rig.controller.transactionBusy)
        XCTAssertEqual(rig.pending.peek()?["link_id"] as? String, "L1")
        rig.controller.onForeground()
        try await assertResumedOnce(rig, .pdd)
    }
}

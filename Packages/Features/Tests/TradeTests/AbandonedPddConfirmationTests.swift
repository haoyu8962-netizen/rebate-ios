import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// [AC-S1-04] 03 §4.5、BR-ID-17 / 22。已拉起的授权仍可查服务端状态，旧购买不得随之复活。
@MainActor
final class AbandonedPddConfirmationTests: AuthorizationPurchaseCase {
    private let owner = RequestOwnership(account: "member-a", generation: 1, epoch: 0)
    private let query = TradeOperations.listUnionBindings

    private func prompt() async -> PurchaseHarness {
        let rig = PurchaseHarness(card: TradeFixtures.card(key: "pdd:milk", platform: "pdd"))
        let original = owner
        rig.controller.jumpOrigin = { "slot-A" }
        rig.controller.jumpSource = { JumpSource(origin: "slot-A", request: original) }
        rig.controller.requestCurrent = { $0 == original }
        rig.controller.loginPurchasePermission = { .allowed }
        rig.ports.launchResults = [true]
        rig.controller.buy(rig.env.card, spm: nil)
        await eventually { rig.opens().count == 1 }
        let plan: TradeObject = [
            "primary": ["type": "scheme", "value": "pdd://auth"],
            "fallbacks": [], "expire_at": TradeFixtures.future(),
        ]
        rig.replyOpen(0, TradeFixtures.fail(30111, ["auth_jump": plan]))
        await eventually { rig.controller.state.dialog == .authSheet(platform: "pdd", busy: false) }
        XCTAssertEqual(rig.pending.peek()?["kind"] as? String, PurchasePendingKeys.kindAuth)
        return rig
    }

    private func launchReturnedFirst(_ rig: PurchaseHarness) async {
        rig.controller.authorize()
        await eventually { rig.ports.launched.count == 1 && rig.controller.state.dialog == nil }
        XCTAssertTrue(rig.api.calls(query).isEmpty)
        rig.controller.onBackground()
        update(rig, .discard)
        XCTAssertNil(rig.pending.peek())
        XCTAssertTrue(rig.api.calls(query).isEmpty)
    }

    private func foregroundReturnedFirst(_ rig: PurchaseHarness) {
        // FakePorts 在返回系统拉起结果前同步执行 onLaunch，复现通知早于回调的顺序。
        rig.ports.onLaunch = { [weak rig] in
            guard let rig else { return }
            rig.controller.onBackground()
            rig.controller.loginPurchasePermission = { .discard }
            rig.controller.loginPurchaseUpdateChanged()
            XCTAssertNil(rig.pending.peek())
            rig.controller.onForeground()
        }
        rig.controller.authorize()
    }

    private func assertConfirmationOnly(_ rig: PurchaseHarness, result: ApiResult) async throws {
        await eventually("已拉起且原归属仍有效，应在返回后确认一次授权状态") { !rig.api.calls(self.query).isEmpty }
        let index = try XCTUnwrap(rig.api.index(of: query))
        XCTAssertEqual(rig.api.expected(query), [owner])
        XCTAssertFalse(rig.controller.transactionBusy, "状态确认不能占住下次购买")
        XCTAssertNil(rig.pending.peek())
        rig.controller.onForeground()
        rig.controller.loginPurchaseUpdateChanged()
        await settle()
        XCTAssertEqual(rig.api.calls(query).count, 1)
        XCTAssertTrue(rig.api.isValid(index))
        rig.api.reply(index, result)
        await settle()
        await laterNotifications(rig)
        XCTAssertEqual(rig.api.calls(query).count, 1)
        XCTAssertEqual(rig.ports.launched.count, 1)
        XCTAssertTrue(rig.sink.events.isEmpty)
        XCTAssertEqual(rig.opens().map { $0.pathParams["link_id"] }, ["L1"])
        XCTAssertNil(rig.pending.peek())
        XCTAssertNil(rig.controller.state.dialog)
        XCTAssertNil(rig.controller.state.toast)
        XCTAssertFalse(rig.controller.state.rateLimited)
        XCTAssertFalse(rig.controller.transactionBusy)
    }

    func testSuccessfulPddLaunchBeforeForegroundStillConfirmsOnceAfterDiscard() async throws {
        let rig = await prompt()
        defer { rig.controller.leave() }
        await launchReturnedFirst(rig)
        rig.controller.onForeground()
        try await assertConfirmationOnly(rig, result: TradeFixtures.ok([
            "items": [["platform": "pdd", "status": "active"]],
        ]))
    }

    func testSuccessfulPddLaunchCallbackAfterForegroundStillConfirmsOnceAfterDiscard() async throws {
        let rig = await prompt()
        defer { rig.controller.leave() }
        foregroundReturnedFirst(rig)
        try await assertConfirmationOnly(rig, result: TradeFixtures.ok([
            "items": [["platform": "pdd", "status": "active"]],
        ]))
    }

    func testUnboundConfirmationAfterDiscardDoesNotOfferAnotherPurchase() async throws {
        let rig = await prompt()
        defer { rig.controller.leave() }
        foregroundReturnedFirst(rig)
        try await assertConfirmationOnly(rig, result: TradeFixtures.ok(["items": []]))
    }

    func testDiscardBeforeLaunchCannotCreateAConfirmationQuery() async {
        let rig = await prompt()
        defer { rig.controller.leave() }
        rig.controller.authorize()
        rig.controller.onBackground()
        update(rig, .discard)
        rig.controller.onForeground()
        await launchPermitDrain()
        await laterNotifications(rig)
        XCTAssertTrue(rig.ports.launched.isEmpty)
        XCTAssertTrue(rig.api.calls(query).isEmpty)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertNil(rig.pending.peek())
    }

    func testFailedPddLaunchCallbackAfterForegroundDoesNotConfirm() async {
        let rig = await prompt()
        defer { rig.controller.leave() }
        rig.ports.launchResults = [false]
        foregroundReturnedFirst(rig)
        await launchPermitDrain()
        await laterNotifications(rig)
        XCTAssertEqual(rig.ports.launched.count, 1)
        XCTAssertTrue(rig.api.calls(query).isEmpty)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertNil(rig.controller.state.dialog)
        XCTAssertNil(rig.pending.peek())
    }

    func testChangedOwnerCannotConfirmPreviousPddLaunchOnReturn() async {
        let rig = await prompt()
        defer { rig.controller.leave() }
        await launchReturnedFirst(rig)
        let next = RequestOwnership(account: "member-b", generation: 2, epoch: 0)
        rig.controller.jumpOrigin = { "slot-B" }
        rig.controller.jumpSource = { JumpSource(origin: "slot-B", request: next) }
        rig.controller.requestCurrent = { $0 == next }
        rig.controller.sessionChanged()
        rig.controller.onForeground()
        await laterNotifications(rig)
        XCTAssertTrue(rig.api.calls(query).isEmpty)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertNil(rig.pending.peek())
    }

    func testPoppedPageCannotConfirmPreviousPddLaunchOnReturn() async {
        let rig = await prompt()
        await launchReturnedFirst(rig)
        rig.controller.leave()
        rig.controller.onForeground()
        await laterNotifications(rig)
        XCTAssertTrue(rig.api.calls(query).isEmpty)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertNil(rig.pending.peek())
    }

    func testNewClickInvalidatesEarlierPddQuery() async throws {
        let rig = try await inFlight(.pdd)
        defer { rig.controller.leave() }
        let index = try XCTUnwrap(rig.api.index(of: query))
        XCTAssertTrue(rig.api.isValid(index))
        rig.env.card = TradeFixtures.card(link: "L2", key: "pdd:tea", platform: "pdd")
        rig.controller.buy(rig.env.card, spm: nil)
        await eventually { rig.opens().count == 2 }
        XCTAssertFalse(rig.api.isValid(index))
        rig.api.reply(index, TradeFixtures.ok(["items": [["platform": "pdd", "status": "active"]]]))
        await settle()
        XCTAssertEqual(rig.opens().map { $0.pathParams["link_id"] }, ["L1", "L2"])
        XCTAssertNil(rig.controller.state.dialog)
    }

    func testNewTaobaoClickKeepsSubmittedBindingButIgnoresItsReply() async throws {
        let rig = try await inFlight(.taobao)
        defer { rig.controller.leave() }
        let operation = TradeOperations.bindUnion
        let previous = try XCTUnwrap(rig.api.index(of: operation))
        rig.controller.abandonLoginPurchase()
        XCTAssertFalse(rig.controller.transactionBusy)
        rig.env.card = TradeFixtures.card(link: "L2", key: "tb:tea")
        rig.controller.buy(rig.env.card, spm: nil)
        await eventually { rig.opens().count == 2 }
        XCTAssertTrue(rig.api.isValid(previous))
        rig.replyOpen(1, TradeFixtures.fail(30101, LaunchPermitFixtures.authData("st2")))
        await eventually { rig.controller.state.dialog == LaunchPermitPurchaseRig.idleSheet }
        let replacement = try XCTUnwrap(rig.pending.peek())
        XCTAssertEqual(replacement["link_id"] as? String, "L2")
        rig.webCode.result = .credential(.webCode("code-2"))
        rig.controller.authorize()
        await eventually { rig.api.calls(operation).count == 2 }
        let next = try XCTUnwrap(rig.api.index(of: operation, nth: 1))
        await settle()
        XCTAssertTrue(rig.api.isValid(previous), "旧绑定已提交，不得随新购买取消")
        XCTAssertEqual(rig.api.pendingCount(), 2)
        rig.api.reply(previous, LaunchPermitFixtures.bound())
        await settle()
        XCTAssertTrue(rig.api.isValid(next))
        XCTAssertEqual(rig.api.pendingCount(), 1)
        XCTAssertEqual(rig.controller.state.dialog, .authSheet(platform: "taobao", busy: true))
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(replacement))
        XCTAssertEqual(rig.opens().map { $0.pathParams["link_id"] }, ["L1", "L2"])
        rig.api.reply(next, LaunchPermitFixtures.bound())
        await eventually { rig.opens().count == 3 }
        await laterNotifications(rig)
        XCTAssertEqual(rig.opens().map { $0.pathParams["link_id"] }, ["L1", "L2", "L2"])
        XCTAssertNotEqual(rig.opens().last?.idempotencyKey, rig.opens().dropLast().last?.idempotencyKey)
        XCTAssertEqual(rig.api.calls(operation).count, 2)
        XCTAssertNil(rig.pending.peek())
        XCTAssertNil(rig.controller.state.dialog)
    }
}

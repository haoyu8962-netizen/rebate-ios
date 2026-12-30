import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// [AC-S1-04] 03 §4.4、BR-ID-10 / 22。控制版本结论和服务端回包的先后，授权和购买均走原执行器。
@MainActor
class AuthorizationPurchaseCase: XCTestCase {
    enum Flow {
        case pdd, taobao

        var operation: String {
            self == .pdd ? TradeOperations.listUnionBindings : TradeOperations.bindUnion
        }
    }

    func update(_ rig: PurchaseHarness, _ permission: LoginPurchasePermission) {
        rig.controller.loginPurchasePermission = { permission }
        rig.controller.loginPurchaseUpdateChanged()
    }

    func inFlight(_ flow: Flow) async throws -> PurchaseHarness {
        let card = flow == .pdd ? TradeFixtures.card(key: "pdd:milk", platform: "pdd") : TradeFixtures.card()
        let rig = PurchaseHarness(card: card)
        rig.controller.loginPurchasePermission = { .allowed }
        rig.controller.buy(card, spm: nil)
        await eventually { rig.opens().count == 1 }
        if flow == .pdd {
            rig.ports.launchResults = [true]
            let plan: TradeObject = [
                "primary": ["type": "universal_link", "value": "https://auth.test/p"],
                "fallbacks": [], "expire_at": TradeFixtures.future(),
            ]
            rig.replyOpen(0, TradeFixtures.fail(30111, ["auth_jump": plan]))
        } else {
            rig.replyOpen(0, TradeFixtures.fail(30101, [
                "auth_url": "https://oauth.test/a?state=st1", "state": "st1", "auth_methods": ["web_code"],
            ]))
        }
        await eventually { rig.controller.state.dialog != nil }
        rig.controller.authorize()
        if flow == .pdd {
            await eventually { rig.ports.launched.count == 1 && rig.controller.state.dialog == nil }
            rig.controller.onBackground()
            rig.controller.onForeground()
        }
        await eventually { rig.api.index(of: flow.operation) != nil }
        let pending = try XCTUnwrap(rig.pending.peek())
        XCTAssertEqual(pending["kind"] as? String, PurchasePendingKeys.kindAuth)
        XCTAssertEqual(pending["link_id"] as? String, "L1")
        XCTAssertEqual(rig.opens().count, 1)
        return rig
    }

    func confirm(_ rig: PurchaseHarness, _ flow: Flow) async throws {
        let index = try XCTUnwrap(rig.api.index(of: flow.operation))
        let data: TradeObject = flow == .pdd
            ? ["items": [["platform": "pdd", "status": "active"]]]
            : ["platform": "taobao", "status": "active"]
        rig.api.reply(index, TradeFixtures.ok(data))
        await settle()
    }

    func assertAuthorizationFinished(_ rig: PurchaseHarness, _ flow: Flow) {
        XCTAssertNil(rig.controller.pendingAuthCode)
        XCTAssertNil(rig.controller.state.dialog, "已确认授权，不应再次提示授权、失败或放弃")
        XCTAssertEqual(rig.api.calls(TradeOperations.listUnionBindings).count, flow == .pdd ? 1 : 0)
        XCTAssertEqual(rig.api.calls(TradeOperations.bindUnion).count, flow == .taobao ? 1 : 0)
        XCTAssertEqual(rig.webCode.calls, flow == .taobao ? 1 : 0)
        XCTAssertEqual(rig.ports.launched.count, flow == .pdd ? 1 : 0)
    }

    func laterNotifications(_ rig: PurchaseHarness) async {
        update(rig, .allowed)
        rig.controller.resumeAfterLogin()
        rig.controller.onBackground()
        rig.controller.onForeground()
        update(rig, .allowed)
        await settle()
    }

    func assertResumedOnce(_ rig: PurchaseHarness, _ flow: Flow) async throws {
        await eventually("版本已允许，授权确认过的原购买没有自动继续") { rig.opens().count == 2 }
        let first = try XCTUnwrap(rig.opens().first?.idempotencyKey)
        let next = try XCTUnwrap(rig.opens().last?.idempotencyKey)
        XCTAssertNotEqual(first, next)
        if flow == .taobao {
            let bind = try XCTUnwrap(rig.api.calls(TradeOperations.bindUnion).first?.idempotencyKey)
            XCTAssertNotEqual(next, bind)
        }
        XCTAssertEqual(rig.opens().map { $0.pathParams["link_id"] }, ["L1", "L1"])
        XCTAssertNil(rig.pending.peek())
        await laterNotifications(rig)
        XCTAssertEqual(rig.opens().count, 2)
        assertAuthorizationFinished(rig, flow)
    }
}

@MainActor
final class AuthorizationPurchaseVersionTests: AuthorizationPurchaseCase {
    private func waitsForApproval(_ flow: Flow) async throws {
        let rig = try await inFlight(flow)
        defer { rig.controller.leave() }
        let pending = try XCTUnwrap(rig.pending.peek())
        update(rig, .waiting)
        try await confirm(rig, flow)
        assertAuthorizationFinished(rig, flow)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertEqual(rig.pending.peek().map(TJSON.encode), TJSON.encode(pending))
        update(rig, .waiting)
        rig.controller.resumeAfterLogin()
        await settle()
        XCTAssertEqual(rig.opens().count, 1, "检查期间不能因普通会话同步而购买")
        update(rig, .allowed)
        try await assertResumedOnce(rig, flow)
    }

    func testPddConfirmationWaitsForVersionThenOpensOnceWithNewKey() async throws {
        try await waitsForApproval(.pdd)
    }

    func testTaobaoBindingWaitsForVersionThenOpensOnceWithNewKey() async throws {
        try await waitsForApproval(.taobao)
    }

    func testDiscardAfterActivePddResultDropsOnlyPurchaseWithoutPromptingAgain() async throws {
        let rig = try await inFlight(.pdd)
        defer { rig.controller.leave() }
        update(rig, .waiting)
        try await confirm(rig, .pdd)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertNotNil(rig.pending.peek())
        update(rig, .discard)
        XCTAssertNil(rig.pending.peek())
        await laterNotifications(rig)
        XCTAssertEqual(rig.opens().count, 1)
        assertAuthorizationFinished(rig, .pdd)
    }

    func testLateTaobaoBindingAfterDiscardCannotReopenEvenIfVersionIsNowAllowed() async throws {
        let rig = try await inFlight(.taobao)
        defer { rig.controller.leave() }
        update(rig, .waiting)
        update(rig, .discard)
        XCTAssertNil(rig.pending.peek())
        update(rig, .allowed)
        try await confirm(rig, .taobao)
        await laterNotifications(rig)
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertNil(rig.pending.peek())
        assertAuthorizationFinished(rig, .taobao)
    }

    func testVersionAllowedInBackgroundWaitsForForegroundAfterPddConfirmation() async throws {
        let rig = try await inFlight(.pdd)
        defer { rig.controller.leave() }
        update(rig, .waiting)
        rig.controller.onBackground()
        try await confirm(rig, .pdd)
        update(rig, .allowed)
        await settle()
        XCTAssertEqual(rig.opens().count, 1)
        XCTAssertNotNil(rig.pending.peek())
        rig.controller.onForeground()
        try await assertResumedOnce(rig, .pdd)
    }

    func testDiscardInBackgroundCannotBeOverwrittenByLaterSuccessfulCheck() async throws {
        let rig = try await inFlight(.pdd)
        defer { rig.controller.leave() }
        rig.controller.onBackground()
        try await confirm(rig, .pdd)
        XCTAssertNotNil(rig.pending.peek())
        update(rig, .discard)
        XCTAssertNil(rig.pending.peek())
        await laterNotifications(rig)
        XCTAssertEqual(rig.opens().count, 1)
        assertAuthorizationFinished(rig, .pdd)
    }
}

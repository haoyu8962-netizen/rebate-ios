import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// [AC-S1-04] [AC-S1-187] 登录已完成，原购买因手机号查询暂缓。测试在详情页内改选进店或离页。
@MainActor
final class HeldPurchaseReplacementTests: XCTestCase {
    private let detail = LoginPurchasePage.detail(platform: "taobao", productKey: "tb:milk")

    private func heldDetail(restored: Bool) async throws -> (PurchaseHarness, ProductShop.Entry) {
        var card = TradeFixtures.card()
        card["shop_name"] = "Shop"
        card["shop_entry"] = true
        let shop = try XCTUnwrap(ProductShop(card)?.entry)
        let original = PurchaseHarness(card: card)
        original.env.isLoggedIn = false
        original.controller.buy(card, spm: detail.spm)
        await eventually { original.opens().count == 1 }
        original.replyOpen(0, TradeFixtures.fail(10001))
        await eventually { original.env.opened.last?.0 == PurchaseRoutes.login }
        original.controller.onBackground()

        let rig: PurchaseHarness
        if restored {
            rig = PurchaseHarness(card: card)
            rig.env.isLoggedIn = false
            let record = try XCTUnwrap(original.pending.peek())
            XCTAssertTrue(rig.pending.register(record))
            let mark = try XCTUnwrap(original.controller.loginPurchaseMark(for: detail))
            rig.controller.restoreLoginPurchase(mark, for: detail, allowed: { true })
            rig.controller.onBackground()
        } else {
            rig = original
        }
        let member = RequestOwnership(account: "member", generation: 11, epoch: 0)
        rig.controller.jumpOrigin = { "signed-in" }
        rig.controller.jumpSource = { JumpSource(origin: "signed-in", request: member) }
        rig.controller.requestCurrent = { $0 == member }
        rig.controller.shopCurrent = { $0 == shop }
        rig.env.statuses[shop.platform] = "on"
        rig.pending.held = true
        rig.env.isLoggedIn = true
        rig.controller.restoredLoginDismissed()
        rig.controller.onForeground()
        rig.controller.sessionChanged()
        rig.controller.resumeAfterLogin()
        XCTAssertEqual(rig.pending.peek()?["link_id"] as? String, "L1")
        XCTAssertEqual(rig.opens().count, restored ? 0 : 1)
        return (rig, shop)
    }

    func testSignedInShopReplacesHeldPurchaseEvenWithoutAnotherLogin() async throws {
        for restored in [false, true] {
            let (rig, shop) = try await heldDetail(restored: restored)
            defer { rig.controller.leave() }
            let operation = TradeOperations.openProductShop
            rig.controller.enterShop(shop)
            XCTAssertNil(rig.pending.peek(), "进店已接管，不能遗留原购买登录待办，冷启动=\(restored)")
            XCTAssertTrue(rig.pending.held)
            await eventually { rig.api.calls(operation).count == 1 }
            let index = try XCTUnwrap(rig.api.index(of: operation))
            rig.api.reply(index, TradeFixtures.fail(30146))
            await eventually { !rig.controller.transactionBusy }
            rig.pending.held = false
            rig.controller.resumeAfterLogin()
            XCTAssertFalse(rig.controller.resumeRestoredClickIfNeeded())
            await settle()
            XCTAssertNil(rig.pending.peek())
            XCTAssertEqual(rig.api.calls(operation).count, 1)
            XCTAssertEqual(rig.opens().count, restored ? 0 : 1)
            XCTAssertTrue(rig.ports.launched.isEmpty)
            XCTAssertTrue(rig.ports.browsed.isEmpty)
        }
    }

    func testUnavailableShopDoesNotCancelHeldPurchase() async throws {
        let (rig, shop) = try await heldDetail(restored: true)
        defer { rig.controller.leave() }
        rig.controller.shopCurrent = { _ in false }
        rig.controller.enterShop(shop)
        XCTAssertEqual(rig.pending.peek()?["link_id"] as? String, "L1")
        XCTAssertTrue(rig.api.calls.isEmpty)
        rig.pending.held = false
        rig.controller.resumeAfterLogin()
        await eventually { rig.opens().count == 1 }
        XCTAssertEqual(rig.opens().first?.pathParams["link_id"], "L1")
        XCTAssertTrue(rig.api.calls(TradeOperations.openProductShop).isEmpty)
        XCTAssertNil(rig.pending.peek())
        rig.replyOpen(0, TradeFixtures.fail(50305))
    }

    func testLeavingRestoredPageWhileHeldDiscardsOnlyItsOwnClick() async throws {
        for replaced in [false, true] {
            let (rig, _) = try await heldDetail(restored: true)
            if replaced {
                var other = try XCTUnwrap(rig.pending.peek())
                other["owner"] = UUID().uuidString.lowercased()
                other["idempotency_key"] = "new-key"
                XCTAssertTrue(rig.pending.register(other))
            }
            rig.controller.leave()
            if replaced {
                XCTAssertEqual(rig.pending.peek()?["idempotency_key"] as? String, "new-key")
            } else {
                XCTAssertNil(rig.pending.peek())
            }
            rig.pending.held = false
            rig.controller.resumeAfterLogin()
            await settle()
            XCTAssertTrue(rig.api.calls.isEmpty)
        }
    }
}

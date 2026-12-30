import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// [AC-S1-04] [AC-S1-187] 游客冷启动回到原详情，改点进店。用本机替身记录请求和外跳。
@MainActor
final class ColdLoginShopTests: XCTestCase {
    private let detail = LoginPurchasePage.detail(platform: "taobao", productKey: "tb:milk")
    private let owner = RequestOwnership(account: "user", generation: 11, epoch: 0)

    private func guestWaitingForShopLogin() async throws -> PurchaseHarness {
        var card = TradeFixtures.card()
        card["shop_name"] = "Shop"
        card["shop_entry"] = true
        let entry = try XCTUnwrap(ProductShop(card)?.entry)
        let old = PurchaseHarness(card: card)
        old.env.isLoggedIn = false
        old.controller.buy(card, spm: detail.spm)
        await eventually { old.opens().count == 1 }
        old.replyOpen(0, TradeFixtures.fail(10001))
        await eventually { old.env.opened.last?.0 == PurchaseRoutes.login }
        old.controller.onBackground()
        let mark = try XCTUnwrap(old.controller.loginPurchaseMark(for: detail))
        let record = try XCTUnwrap(old.pending.peek())

        let fresh = PurchaseHarness(card: card)
        fresh.env.isLoggedIn = false
        fresh.env.statuses[entry.platform] = "on"
        fresh.controller.shopCurrent = { $0 == entry }
        fresh.pendingClock.now = old.pendingClock.now
        XCTAssertTrue(fresh.pending.register(record))
        fresh.pendingClock.now += 3000
        fresh.controller.restoreLoginPurchase(mark, for: detail, allowed: { true })
        XCTAssertTrue(fresh.controller.resumeRestoredClickIfNeeded())
        XCTAssertEqual(fresh.controller.loginPurchaseMark(for: detail), mark)

        fresh.controller.enterShop(entry)
        XCTAssertEqual(fresh.env.opened.map(\.0), [PurchaseRoutes.login])
        fresh.controller.onBackground()
        let shop = try XCTUnwrap(fresh.pending.peek())
        XCTAssertNil(shop["link_id"])
        XCTAssertEqual(shop["product_key"] as? String, entry.productKey)
        XCTAssertTrue(fresh.api.calls.isEmpty)
        return fresh
    }

    private func signIn(_ rig: PurchaseHarness) {
        let signedIn = owner
        rig.env.isLoggedIn = true
        rig.controller.jumpOrigin = { "signed-in" }
        rig.controller.jumpSource = { JumpSource(origin: "signed-in", request: signedIn) }
        rig.controller.requestCurrent = { $0 == signedIn }
        rig.controller.sessionChanged()
        rig.controller.resumeAfterLogin()
    }

    func testShopReplacesRestoredPurchaseAndOpensOnceAfterLogin() async throws {
        let rig = try await guestWaitingForShopLogin()
        defer { rig.controller.leave() }
        let key = try XCTUnwrap(rig.pending.peek()?["idempotency_key"] as? String)
        let url = "https://shop.example.test/attributed"
        rig.ports.launchResults = [true]
        signIn(rig)
        rig.controller.resumeAfterLogin()
        XCTAssertTrue(rig.api.calls.isEmpty)
        XCTAssertEqual(rig.pending.peek()?["idempotency_key"] as? String, key)
        rig.controller.restoredLoginDismissed()
        rig.controller.onForeground()

        let operation = TradeOperations.openProductShop
        await eventually("登录页关闭后应发送进店请求") { !rig.api.calls.isEmpty }
        let index = try XCTUnwrap(rig.api.index(of: operation))
        XCTAssertNil(rig.pending.peek())
        XCTAssertEqual(rig.api.calls[index].pathParams, ["product_key": "tb:milk"])
        XCTAssertEqual(rig.api.calls[index].idempotencyKey, key)
        XCTAssertEqual(rig.api.expected(operation), [owner])
        rig.api.reply(index, TradeFixtures.ok(["jump": [
            "primary": ["type": "universal_link", "value": url],
            "fallbacks": [], "expire_at": TradeFixtures.future(),
        ] as TradeObject]))
        await eventually { !rig.controller.transactionBusy && !rig.ports.launched.isEmpty }

        // 旧配置监听与重复登录通知晚到，不得重发进店或恢复原商品购买。
        XCTAssertFalse(rig.controller.resumeRestoredClickIfNeeded())
        rig.controller.resumeAfterLogin()
        rig.controller.onForeground()
        await settle()
        XCTAssertEqual(rig.api.calls.map(\.operationId), [operation])
        XCTAssertEqual(rig.ports.launched.map(\.1), [url])
        XCTAssertTrue(rig.ports.browsed.isEmpty)
        XCTAssertNil(rig.pending.peek())
    }

    func testCancelledShopLoginCannotReplayEitherActionOnLaterSignIn() async throws {
        let rig = try await guestWaitingForShopLogin()
        defer { rig.controller.leave() }
        rig.controller.restoredLoginDismissed()
        rig.controller.onForeground()
        XCTAssertNil(rig.pending.peek())
        signIn(rig)
        XCTAssertFalse(rig.controller.resumeRestoredClickIfNeeded())
        rig.controller.onForeground()
        await settle()
        XCTAssertTrue(rig.api.calls.isEmpty)
        XCTAssertTrue(rig.ports.launched.isEmpty)
        XCTAssertTrue(rig.ports.browsed.isEmpty)
    }
}

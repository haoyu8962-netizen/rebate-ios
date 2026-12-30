import CouliNetwork
import Foundation
@testable import Trade
import XCTest

@MainActor
final class ProductSessionPurchaseTests: XCTestCase {
    private final class Availability {
        var current = true
    }

    func testSimilarKeepsFullTitleWithinSearchContractWithoutSplittingGraphemes() {
        let prefix = String(repeating: "花", count: 99)
        let long = prefix + "👩🏽‍💼粥"
        let params = OpenPurchaseController.similarParams([
            "title": long, "platform": "taobao", "link_id": "exclude", "item_ref": "exclude", "product_key": "exclude",
        ])
        XCTAssertEqual(params, ["q": prefix, "platform": "taobao"])
        let full = prefix + "壶"
        XCTAssertEqual(OpenPurchaseController.similarParams(["title": full + "子"])["q"], full)
        XCTAssertTrue(OpenPurchaseController.similarParams(["link_id": "unrelated"]).isEmpty)
    }

    func testStoppedWhileQueuedCancelsBeforeSendingOrWaitingForTimeout() async {
        let rig = PurchaseHarness()
        let availability = Availability()
        rig.controller.productCurrent = { _ in availability.current }
        rig.controller.buy(rig.env.card, spm: nil)
        XCTAssertEqual(rig.controller.state.phase, .loading)
        availability.current = false
        await eventually { rig.controller.state.phase == .idle }
        XCTAssertTrue(rig.opens().isEmpty)
        XCTAssertFalse(rig.controller.transactionBusy)
        XCTAssertTrue(rig.ports.launched.isEmpty)
        XCTAssertTrue(rig.sink.events.isEmpty)
    }

    func testStopWhileOpeningDropsLatePriceDialogAndJump() async {
        let rig = PurchaseHarness()
        let availability = Availability()
        rig.controller.productCurrent = { _ in availability.current }
        rig.controller.buy(rig.env.card, spm: nil)
        await eventually { rig.opens().count == 1 }
        availability.current = false
        rig.replyOpen(0, TradeFixtures.ok(TradeFixtures.open(extra: [
            "price_changed": true, "new_final_price_fen": 6700, "new_link_id": "different",
        ])))
        await eventually { rig.controller.state.phase == .idle }
        await settle()
        XCTAssertNil(rig.controller.state.dialog)
        XCTAssertFalse(rig.controller.transactionBusy)
        XCTAssertTrue(rig.ports.launched.isEmpty)
        XCTAssertTrue(rig.sink.events.isEmpty)
        XCTAssertNotEqual(rig.env.card["link_id"] as? String, "different")
        rig.controller.buy(rig.env.card, spm: nil)
        await settle()
        XCTAssertEqual(rig.opens().count, 1)
    }

    func testOnlyOnePurchaseAcrossPagesUntilCancelIncludingTimeoutAndSameKeyRetry() async {
        let first = PurchaseHarness()
        let second = PurchaseHarness(card: TradeFixtures.card(key: "jd:cup", platform: "jd"))
        let available: @MainActor () -> Bool = { [weak first, weak second] in
            first?.controller.transactionBusy == false && second?.controller.transactionBusy == false
        }
        first.controller.canStartPurchase = available
        second.controller.canStartPurchase = available
        first.controller.buy(first.env.card, spm: nil)
        second.controller.buy(second.env.card, spm: nil)
        await eventually { first.opens().count == 1 }
        XCTAssertTrue(second.opens().isEmpty)
        first.sleeper.fire(8000)
        await eventually { first.controller.state.phase == .timeout }
        first.controller.buy(first.env.card, spm: nil)
        second.controller.buy(second.env.card, spm: nil)
        await settle()
        XCTAssertEqual(first.opens().count, 1)
        XCTAssertTrue(second.opens().isEmpty)
        first.controller.retryAfterTimeout()
        await eventually { first.opens().count == 2 }
        XCTAssertEqual(first.opens().first?.idempotencyKey, first.opens().last?.idempotencyKey)
        first.controller.cancelLoading()
        second.controller.buy(second.env.card, spm: nil)
        await eventually { second.opens().count == 1 }
        XCTAssertEqual(second.opens().first?.idempotencyKey, "key-1")
        second.controller.cancelLoading()
    }
}

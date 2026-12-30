import CouliNetwork
import Foundation
@testable import Trade
import XCTest

@MainActor
final class LinkLandingTests: XCTestCase {
    private func read(
        _ item: TradeObject = TradeFixtures.card(), signedIn: Bool = true,
        kind: String = "share", owner: Any = false
    ) -> LinkLanding? {
        let value: TradeObject = [
            "product_card": item, "viewer_is_sharer": owner, "link_kind": kind,
            "quoted_at": "2026-10-02T09:30:00+08:00",
        ]
        return LinkLanding(
            data: try? JSONSerialization.data(withJSONObject: value),
            requested: "L1",
            signedIn: signedIn
        )
    }

    func testReadHasNoBodyAndCannotTurnIntoAnOpenOrArbitraryPath() throws {
        let id = "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5a70"
        let call = try XCTUnwrap(LinkLanding.read(id))
        XCTAssertEqual(call.operationId, "getLink")
        XCTAssertEqual(call.pathParams, ["link_id": id])
        XCTAssertFalse(call.fromProductCard)
        XCTAssertNil(call.idempotencyKey)
        XCTAssertNil(call.body)
        XCTAssertNil(call.query)
        for input in [
            "",
            " ",
            "..",
            "a/b",
            "a?b",
            "a#b",
            "%2f",
            "https://example.test",
            String(repeating: "x", count: 65),
        ] {
            XCTAssertNil(LinkLanding.read(input))
        }
    }

    func testOwnerHintNeedsASignedInSharerAndTheCorrectLink() {
        XCTAssertEqual(read(owner: true)?.viewerIsSharer, true)
        XCTAssertEqual(read(signedIn: false, owner: true)?.viewerIsSharer, false)
        XCTAssertEqual(read(kind: "other", owner: true)?.viewerIsSharer, false)
        XCTAssertEqual(read(owner: false)?.viewerIsSharer, false)
        XCTAssertNil(read(kind: "unregistered"))
        XCTAssertNil(read(owner: 1))
        XCTAssertNil(read(TradeFixtures.card(link: "another")))
        XCTAssertNil(read(TradeFixtures.card(platform: "new-platform")))
        XCTAssertNil(LinkLanding(data: nil, requested: "L1", signedIn: true))
    }

    func testOnlyPublicPriceFieldsSurviveEvenFromAFullProduct() throws {
        var raw = TradeFixtures.card()
        raw["pid"] = "external"
        raw["benefit_tags"] = ["unrelated"]
        raw["quoted_at"] = "untrusted-inner-date"
        let page = try XCTUnwrap(read(raw))
        XCTAssertEqual(page.card["final_price_fen"] as? Int, 4678)
        XCTAssertEqual(page.card["quoted_at"] as? String, "2026-10-02T09:30:00+08:00")
        for key in ["cta", "rebate_basis", "rebate_min_fen", "rebate_max_fen", "est_net_price_fen",
                    "benefit_tags", "item_ref", "pid", "disclaimer_keys"] {
            XCTAssertNil(page.card[key])
        }
        raw["coupon_fen"] = -1
        raw["price_fen"] = true
        raw["final_price_fen"] = 200.5
        let bad = try XCTUnwrap(read(raw))
        for key in ["price_fen", "coupon_fen", "final_price_fen"] {
            XCTAssertTrue(bad.card[key] is NSNull)
        }
    }

    func testDelayedUpdatesCannotSwitchLinkOrProduct() throws {
        let page = try XCTUnwrap(read())
        let next = try XCTUnwrap(page.updating(page.card) { CardPatch.apply($0, ["new_link_id": "L2"]) })
        XCTAssertEqual(next.linkID, "L2")
        XCTAssertNil(next.updating(page.card) { _ in XCTFail("不应处理旧 link"); return [:] })
        XCTAssertNil(page.updating(page.card) { _ in TradeFixtures.card(key: "unrelated") })
        XCTAssertNil(page.updating(page.card) { _ in TradeFixtures.card(platform: "jd") })
        XCTAssertNil(page.updating(page.card) { _ in TradeFixtures.card(link: "a/b") })
    }

    func testInvalidResponsesNeverAuthorizeOrRefetch() async throws {
        for code in [30144, 30102, 30111] {
            let card = code == 30111 ? TradeFixtures.card(key: "pdd:x", platform: "pdd") : TradeFixtures.card()
            let rig = try PurchaseHarness(card: XCTUnwrap(read(card)).card)
            var invalid: [LinkLanding.InvalidReason] = []
            rig.controller.onLinkInvalid = { invalid.append($0) }
            rig.controller.buy(rig.env.card, spm: nil)
            await eventually { rig.opens().count == 1 }
            XCTAssertFalse(try XCTUnwrap(rig.opens().first).fromProductCard)
            rig.replyOpen(0, TradeFixtures.fail(code, code == 30144 ? [:] : ["reason": "sharer_auth_invalid"]))
            await eventually { !invalid.isEmpty }
            XCTAssertEqual(invalid, [code == 30144 ? .notFound : .sharerUnavailable])
            XCTAssertNil(rig.controller.state.toast)
            XCTAssertNil(rig.controller.state.dialog)
            XCTAssertNil(rig.controller.pendingAuthCode)
            XCTAssertTrue(rig.env.refetches.isEmpty)
            XCTAssertTrue(rig.env.opened.isEmpty)
            XCTAssertTrue(rig.ports.launched.isEmpty)
            XCTAssertNil(rig.pending.peek())
            XCTAssertEqual(rig.opens().count, 1)
        }
    }

    func testOnlyExplicitSharerReasonUsesInvalidState() {
        for code in [30102, 30111] {
            XCTAssertNil(LinkLanding.InvalidReason(code: code, reason: nil))
            XCTAssertNil(LinkLanding.InvalidReason(code: code, reason: "auth_unavailable"))
        }
        XCTAssertNil(LinkLanding.InvalidReason(code: 30101, reason: "sharer_auth_invalid"))
    }

    func testGuestBuysThroughOriginalLinkWithoutLoginOrReferralFields() async throws {
        let rig = try PurchaseHarness(card: XCTUnwrap(read(signedIn: false)).card)
        rig.env.isLoggedIn = false
        rig.controller.onLinkInvalid = { _ in XCTFail("有效链接误判失效") }
        rig.ports.launchResults = [true]
        rig.controller.buy(rig.env.card, spm: "LinkLanding.card.buy")
        await eventually { rig.opens().count == 1 }
        let call = try XCTUnwrap(rig.opens().first)
        XCTAssertEqual(call.pathParams, ["link_id": "L1"])
        let fields = TradeFixtures.body(call)
        for key in ["pid", "scene", "user_id", "no_rebate", "rebate_max_fen", "relation_id"] {
            XCTAssertNil(fields[key])
        }
        rig.replyOpen(0, TradeFixtures.ok(TradeFixtures.open()))
        await eventually { rig.ports.launched.count == 1 }
        XCTAssertTrue(rig.env.opened.isEmpty)
        XCTAssertTrue(rig.env.refetches.isEmpty)
        XCTAssertTrue(rig.api.calls(TradeOperations.getTips).isEmpty)
    }

    func testRequoteAndCancelKeepTheNewLinkAndPriceWithoutPublishingRebate() async throws {
        let rig = try PurchaseHarness(card: XCTUnwrap(read(owner: true)).card)
        var published = 0
        rig.controller.onLinkInvalid = { _ in XCTFail("有效链接误判失效") }
        rig.controller.onRecheck = { _ in published += 1 }
        rig.controller.buy(rig.env.card, spm: nil)
        await eventually { rig.opens().count == 1 }
        rig.replyOpen(0, TradeFixtures.ok(TradeFixtures.open(extra: [
            "new_link_id": "L2", "price_changed": true, "new_final_price_fen": 5280,
        ])))
        await eventually { rig.controller.state.dialog != nil }
        XCTAssertEqual(rig.controller.state.dialog, .confirmPrice(oldFen: 4678, newFen: 5280, rebateGone: false,
                                                                  coupon: false))
        rig.controller.dismissDialog()
        XCTAssertEqual(rig.env.card["link_id"] as? String, "L2")
        XCTAssertEqual(rig.env.card["final_price_fen"] as? Int, 5280)
        XCTAssertEqual(rig.env.card["quoted_at"] as? String, "2026-10-09T10:00:00+08:00")
        XCTAssertNil(rig.env.card["rebate_max_fen"])
        XCTAssertNil(rig.env.card["cta"])
        XCTAssertTrue(rig.env.card["coupon_fen"] is NSNull)
        XCTAssertTrue(rig.ports.launched.isEmpty)
        XCTAssertEqual(published, 0)
        XCTAssertTrue(rig.env.refetches.isEmpty)
        rig.controller.buy(rig.env.card, spm: nil)
        await eventually { rig.opens().count == 2 }
        XCTAssertEqual(rig.opens()[1].pathParams["link_id"], "L2")
        rig.replyOpen(1, TradeFixtures.fail(30131))
    }
}

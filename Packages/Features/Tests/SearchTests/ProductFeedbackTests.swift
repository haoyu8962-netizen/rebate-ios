import CouliNetwork
import Foundation
@testable import ProductSearch
import XCTest

@MainActor
final class ProductFeedbackTests: XCTestCase {
    @MainActor private final class Flow {
        let api = ManualSearchApi()
        var owner: RequestOwnership? = RequestOwnership(account: nil, generation: 3, epoch: 2)
        var card: [String: Any] = [
            "product_key": "tb:milk", "platform": "taobao", "item_ref": "ref & 1",
            "link_id": "link-a", "quoted_at": "2026-12-05T07:12:00.456+08:00", "availability": "ok",
            "price_fen": 5678, "final_price_fen": 4678, "coupon_fen": 1000,
            "rebate_min_fen": 123, "rebate_max_fen": 123, "title": "Milk", "user_id": "localUser", "contact": "omit",
        ]
        var successes = 0
        var showAmount = true

        var quote: ProductFeedbackQuote? {
            ProductFeedbackQuote(product: card, showingSingleRebate: showAmount)
        }

        func create() -> ProductFeedbackController {
            let ui = ProductFeedbackController(api: api, currentOwner: { self.owner }, currentQuote: { self.quote })
            ui.applyRefresh = { fresh, _ in self.card = fresh }
            ui.onSent = { self.successes += 1 }
            return ui
        }

        func submit() async -> ProductFeedbackController {
            let ui = create()
            ui.open()
            ui.select(.price)
            ui.edit(" mismatch ")
            ui.submit()
            await eventually { self.api.count == 1 }
            return ui
        }

        func answer(_ request: Int, code: Int = 0, json: String = #"{"feedback_id":"f1"}"#) {
            api.respond(request, SearchFixtures.envelope(code, data: json))
        }

        func body(_ request: Int) throws -> [String: Any] {
            try XCTUnwrap(JSON.parse(api.call(request).body.map { Data($0.utf8) }))
        }
    }

    func testRequiresConsentAndMatchingUsableQuote() {
        let flow = Flow()
        flow.owner = nil
        let ui = flow.create()
        XCTAssertFalse(ui.visible)
        ui.open()
        XCTAssertFalse(ui.presented)
        for (field, value) in [
            ("link_id", ""), ("platform", "unknown"), ("quoted_at", "bad"), ("availability", "off_shelf"),
            ("availability", "price_unavailable"), ("product_key", ""), (
                "item_ref",
                String(repeating: "a", count: 1025)
            ),
        ] {
            let other = Flow()
            other.card[field] = value
            XCTAssertNil(other.quote, field)
        }
        flow.card["client_price_pending"] = true
        XCTAssertNil(flow.quote)
        flow.card["client_price_pending"] = false
        flow.card["final_price_fen"] = true
        XCTAssertNil(flow.quote)
    }

    func testRequiredChoiceOptionalNoteBoundaryAndDismissalReset() {
        let ui = Flow().create()
        ui.open()
        ui.edit("Text")
        ui.submit()
        XCTAssertFalse(ui.canSubmit)
        XCTAssertEqual(ProductFeedbackReason.allCases.map(\.rawValue), ["price", "rebate", "info", "other"])
        for item in ProductFeedbackReason.allCases {
            ui.select(item)
            XCTAssertEqual(ui.reason, item)
        }
        let allowed = String(repeating: "价", count: 99)
        ui.edit(allowed + "👨‍👩‍👦")
        XCTAssertEqual(ui.note, allowed)
        ui.edit(allowed + "格格")
        XCTAssertEqual(ui.note, allowed + "格")
        XCTAssertTrue(ui.canSubmit)
        ui.dismiss()
        ui.open()
        XCTAssertNil(ui.reason)
        XCTAssertEqual(ui.note, "")
        XCTAssertFalse(ui.canSubmit)
    }

    func testRangeAndHiddenRebatesAreNullAndNoteIsOptional() throws {
        let flow = Flow()
        XCTAssertEqual(flow.quote?.rebateFen, 123)
        flow.showAmount = false
        XCTAssertNil(flow.quote?.rebateFen)
        flow.showAmount = true
        flow.card["rebate_max_fen"] = 234
        flow.card["item_ref"] = NSNull()
        let quote = try XCTUnwrap(flow.quote)
        let payload = try XCTUnwrap(quote.body(reason: .info, note: "  \n "))
        let fields = try XCTUnwrap(JSON.parse(Data(payload.utf8)))
        XCTAssertTrue(fields["shown_rebate_fen"] is NSNull)
        XCTAssertNil(fields["item_ref"])
        XCTAssertNil(fields["note"])
    }

    func testSendsOnlyDeclaredFieldsAndSuppressesDuplicateTaps() async throws {
        let flow = Flow()
        let ui = await flow.submit()
        ui.submit()
        ui.edit("other note")
        ui.select(.other)
        let call = flow.api.call(0)
        XCTAssertEqual(call.operationId, "submitProductFeedback")
        XCTAssertEqual(call.pathParams, ["product_key": "tb:milk"])
        XCTAssertEqual(flow.api.expectedSeen.compactMap(\.self).first, flow.owner)
        XCTAssertNotNil(call.idempotencyKey)
        XCTAssertEqual(ui.phase, .sending)
        let body = try flow.body(0)
        XCTAssertEqual(Set(body.keys), [
            "platform", "link_id", "item_ref", "quoted_at", "shown_final_price_fen", "shown_rebate_fen", "reason",
            "note",
        ])
        XCTAssertEqual(body["note"] as? String, "mismatch")
        XCTAssertEqual(body["reason"] as? String, "price")
        XCTAssertEqual(body["shown_final_price_fen"] as? Int, 4678)
        XCTAssertEqual(body["shown_rebate_fen"] as? Int, 123)
        flow.answer(0)
        await eventually { !ui.presented }
        XCTAssertEqual(flow.api.count, 1)
        XCTAssertEqual(flow.successes, 1)
        XCTAssertEqual(ui.note, "")
    }

    func testIndeterminateResponseReusesKeyButChangingNoteStartsNewAction() async {
        let flow = Flow()
        let ui = await flow.submit()
        flow.answer(0, json: "{}")
        await eventually { ui.canSubmit }
        XCTAssertTrue(ui.presented)
        XCTAssertNotNil(ui.error)
        ui.submit()
        await eventually { flow.api.count == 2 }
        XCTAssertEqual(flow.api.call(1).idempotencyKey, flow.api.call(0).idempotencyKey)
        flow.answer(1, code: 50401)
        await eventually { ui.canSubmit }
        ui.edit("another issue")
        ui.submit()
        await eventually { flow.api.count == 3 }
        XCTAssertNotEqual(flow.api.call(2).idempotencyKey, flow.api.call(1).idempotencyKey)
        flow.answer(2)
        await eventually { flow.successes == 1 }
    }

    func testAccountRevocationAndPageExitDropDraftAndLateReply() async {
        for path in ["account", "withdraw", "leave", "close"] {
            let flow = Flow()
            let ui = await flow.submit()
            switch path {
            case "account": flow.owner = RequestOwnership(account: "B", generation: 4, epoch: 2)
            case "withdraw": flow.owner = nil
            case "leave": ui.leave()
            default: ui.dismiss()
            }
            ui.recheck()
            XCTAssertFalse(flow.api.isValid(0))
            flow.answer(0)
            await settle()
            XCTAssertEqual(flow.successes, 0)
            XCTAssertFalse(ui.presented)
            XCTAssertEqual(ui.note, "")
        }
    }

    func testDisabledResponsePreservesInputButPreventsNewPost() async {
        let flow = Flow()
        let ui = await flow.submit()
        flow.answer(0, code: 30145)
        await eventually { ui.phase == .unavailable }
        XCTAssertTrue(ui.presented)
        XCTAssertEqual(ui.note, " mismatch ")
        XCTAssertEqual(ui.reason, .price)
        XCTAssertEqual(ui.error?.textKey, "error.30145")
        XCTAssertFalse(ui.canSubmit)
        ui.submit()
        XCTAssertEqual(flow.api.count, 1)
    }

    func testTooFrequentHonorsRetryAfterAndPreservesChoice() async {
        let flow = Flow()
        let ui = await flow.submit()
        flow.answer(0, code: 42901)
        await eventually { ui.retryBlocked }
        ui.submit()
        XCTAssertFalse(ui.canSubmit)
        XCTAssertEqual(flow.api.count, 1)
        await eventually { !ui.retryBlocked }
        XCTAssertEqual(ui.reason, .price)
        XCTAssertTrue(ui.canSubmit)
    }

    func testQuoteChangeRequiresAnotherExplicitSubmit() async throws {
        let flow = Flow()
        let ui = flow.create()
        ui.open()
        ui.select(.price)
        flow.card["link_id"] = "b"
        flow.card["final_price_fen"] = 5000
        ui.submit()
        XCTAssertEqual(flow.api.count, 0)
        XCTAssertEqual(ui.replacement?.finalPriceFen, 5000)
        ui.submit()
        await eventually { flow.api.count == 1 }
        XCTAssertEqual(try flow.body(0)["link_id"] as? String, "b")
        flow.answer(0)
        await eventually { flow.successes == 1 }
    }

    func testExpiredLinkRefetchesMatchingCardAndKeepsDraftUntilManualSubmit() async throws {
        let flow = Flow()
        let ui = await flow.submit()
        flow.answer(0, code: 30144)
        await eventually { flow.api.count == 2 }
        XCTAssertEqual(flow.api.call(1).operationId, "getProduct")
        XCTAssertEqual(flow.api.call(1).query, "item_ref=ref%20%26%201")
        flow.answer(1, code: 50401)
        await eventually { ui.phase == .refreshFailed }
        ui.retryRefresh()
        await eventually { flow.api.count == 3 }
        var fresh = flow.card
        fresh["link_id"] = "link-b"
        let data = try JSONSerialization.data(withJSONObject: fresh)
        flow.answer(2, json: try XCTUnwrap(String(data: data, encoding: .utf8)))
        await eventually { ui.replacement?.linkId == "link-b" }
        XCTAssertEqual(ui.note, " mismatch ")
        XCTAssertEqual(flow.api.count, 3)
        ui.submit()
        await eventually { flow.api.count == 4 }
        XCTAssertEqual(try flow.body(3)["link_id"] as? String, "link-b")
        XCTAssertNotEqual(flow.api.call(0).idempotencyKey, flow.api.call(3).idempotencyKey)
        flow.answer(3)
        await eventually { flow.successes == 1 }
    }
}

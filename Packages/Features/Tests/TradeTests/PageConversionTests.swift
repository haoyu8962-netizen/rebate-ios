import CouliNetwork
import Foundation
@testable import Trade
import XCTest

@MainActor
final class PageConversionTests: XCTestCase {
    private let rig = PurchaseHarness()
    private let input = PageConversion(input: .product(key: "jd:1001", itemRef: "a+/=%:b"), platform: "jd", spm: "web")
    private var controller: OpenPurchaseController {
        rig.controller
    }

    private var conversions: [ApiCall] {
        rig.api.calls(TradeOperations.convertLink)
    }

    private func start(_ request: PageConversion? = nil, current: @escaping @MainActor () -> Bool = { true })
        -> Task<PageConversionResult, Never> {
        let body = request ?? input
        return Task { await controller.convertAndOpen(body, isCurrent: current) }
    }

    private func reply(_ extra: TradeObject = [:], step: String = "scheme", nth: Int = 0) async throws {
        await eventually { self.conversions.count > nth }
        let index = try XCTUnwrap(rig.api.index(of: TradeOperations.convertLink, nth: nth))
        let steps = [["type": step, "value": "https://shop.test/redirect"]]
        let data = TradeFixtures.open(steps: steps, extra: ["link_id": "converted"].merging(extra) { _, new in new })
        rig.api.reply(index, TradeFixtures.ok(data))
    }

    func testExactProductBodyAndResultOnlyAfterRealLaunch() async throws {
        rig.ports.installedValue = TradeConstants.installedTrue
        rig.ports.launchResults = [true]
        let task = start()
        try await reply(["new_link_id": "replacement"])
        let value = await task.value
        XCTAssertEqual(value, .jump(jumped: true, step: "scheme"))
        let call = try XCTUnwrap(conversions.first)
        XCTAssertTrue(call.pathParams.isEmpty)
        XCTAssertEqual(TradeFixtures.body(call) as? [String: String], [
            "platform": "jd", "scene": "h5", "installed": "unknown",
            "spm": "web", "product_key": "jd:1001", "item_ref": "a+/=%:b",
        ])
        XCTAssertNotNil(call.idempotencyKey)
        XCTAssertTrue(rig.opens().isEmpty)
        XCTAssertEqual(rig.ports.launched.count, 1)
        XCTAssertEqual(rig.sink.events.first?["link_id"] as? String, "replacement")
        XCTAssertEqual(rig.sink.events.first?["attempt_id"] as? String, "A1")
        XCTAssertFalse(controller.transactionBusy)
    }

    func testURLWithServerFailureNeverOpensTheInputItself() async throws {
        let url = "https://product.test/path?id=82"
        let task = start(PageConversion(input: .url(url), platform: "jd", spm: nil))
        try await reply()
        let value = await task.value
        XCTAssertEqual(value, .jump(jumped: false, step: "scheme"))
        XCTAssertEqual(rig.ports.launched.map(\.1), ["https://shop.test/redirect"])
        XCTAssertTrue(rig.ports.browsed.isEmpty)
        XCTAssertEqual(TradeFixtures.body(try XCTUnwrap(conversions.first)) as? [String: String], [
            "platform": "jd", "scene": "h5", "installed": "unknown", "url": url,
        ])
    }

    func testProductWithoutPlatformUsesOpaqueLookupAndOriginalReference() async throws {
        let task = start(PageConversion(input: input.input, platform: nil, spm: nil))
        await eventually { !self.rig.api.calls.isEmpty }
        let call = try XCTUnwrap(rig.api.calls.first)
        XCTAssertEqual(call.operationId, TradeOperations.getProduct)
        XCTAssertEqual(call.pathParams["product_key"], "jd:1001")
        XCTAssertEqual(call.query, "item_ref=a%2B%2F%3D%25%3Ab")
        rig.api.reply(0, TradeFixtures.ok([
            "platform": "jd", "product_key": "jd:1001", "link_id": "ignored", "item_ref": "different",
        ]))
        try await reply(step: "copy_tpwd")
        let value = await task.value
        XCTAssertEqual(value, .jump(jumped: true, step: "copy_tpwd"))
        XCTAssertEqual(TradeFixtures.body(try XCTUnwrap(conversions.first))["item_ref"] as? String, "a+/=%:b")
        XCTAssertTrue(rig.opens().isEmpty)
        XCTAssertEqual(rig.ports.copied.count, 1)
    }

    func testMismatchedProductOrInvalidResponseCannotJump() async {
        let task = start(PageConversion(input: input.input, platform: nil, spm: nil))
        await eventually { !self.rig.api.calls.isEmpty }
        rig.api.reply(0, TradeFixtures.ok(["platform": "jd", "product_key": "jd:other"]))
        let value = await task.value
        XCTAssertEqual(value, .failed)
        XCTAssertTrue(conversions.isEmpty)
        XCTAssertTrue(rig.ports.launched.isEmpty)
    }

    func testMissingRegisteredLinkCannotBeReplacedWithNewLinkAlone() async throws {
        let task = start()
        try await reply(["link_id": NSNull(), "new_link_id": "not-enough"])
        let value = await task.value
        XCTAssertEqual(value, .failed)
        XCTAssertTrue(rig.ports.launched.isEmpty)
        XCTAssertTrue(rig.sink.events.isEmpty)
    }

    func testNoDuplicatePurchaseWhileWaitingForPriceAndCancel() async throws {
        let task = start()
        try await reply(["price_changed": true, "new_final_price_fen": 5467])
        await eventually { self.controller.state.dialog != nil }
        XCTAssertTrue(controller.transactionBusy)
        XCTAssertTrue(rig.ports.launched.isEmpty)
        let second = await controller.convertAndOpen(input, isCurrent: { true })
        XCTAssertEqual(second, .failed)
        XCTAssertEqual(conversions.count, 1)
        controller.dismissDialog()
        let value = await task.value
        XCTAssertEqual(value, .cancelled)
        XCTAssertFalse(controller.transactionBusy)
        XCTAssertTrue(rig.ports.launched.isEmpty)
    }

    func testChangeConfirmedExecutesThePlanOnce() async throws {
        rig.ports.launchResults = [true]
        let task = start()
        try await reply(["price_changed": true, "new_final_price_fen": 5400])
        await eventually { self.controller.state.dialog != nil }
        let ticket = controller.state.dialogTicket
        controller.confirm(ticket)
        controller.confirm(ticket)
        let value = await task.value
        XCTAssertEqual(value, .jump(jumped: true, step: "scheme"))
        XCTAssertEqual(rig.ports.launched.count, 1)
        XCTAssertEqual(conversions.count, 1)
    }

    func testBackgroundAndDocumentCancellationReleaseTransaction() async {
        let task = start()
        await eventually { !self.conversions.isEmpty }
        controller.onBackground()
        let value = await task.value
        XCTAssertEqual(value, .cancelled)
        XCTAssertFalse(rig.api.isValid(0))
        XCTAssertTrue(rig.ports.launched.isEmpty)
        XCTAssertFalse(controller.transactionBusy)
    }

    func testChangedAccountAfterQuoteBeforeConfirmation() async throws {
        var origin = "a"
        controller.jumpOrigin = { origin }
        let task = start()
        try await reply(["price_changed": true])
        await eventually { self.controller.state.dialog != nil }
        origin = "b"
        controller.confirm()
        let value = await task.value
        XCTAssertEqual(value, .failed)
        XCTAssertTrue(rig.ports.launched.isEmpty)
        XCTAssertTrue(rig.api.calls(TradeOperations.getTips).isEmpty)
    }

    func testTimeoutRetryKeepsKeyAndBody() async throws {
        let task = start()
        await eventually { !self.conversions.isEmpty }
        rig.sleeper.fire(OpenPurchaseController.timeoutMillis)
        await eventually { self.controller.state.phase == .timeout }
        XCTAssertTrue(controller.transactionBusy)
        controller.retryAfterTimeout()
        try await reply(nth: 1)
        let value = await task.value
        XCTAssertEqual(value, .jump(jumped: false, step: "scheme"))
        XCTAssertEqual(conversions.count, 2)
        XCTAssertEqual(conversions.first?.body, conversions.last?.body)
        XCTAssertEqual(conversions.first?.idempotencyKey, conversions.last?.idempotencyKey)
        XCTAssertFalse(rig.api.isValid(0))
    }

    func testAuthThenRetryUsesConvertAgainAndNeverForwardsSessionData() async throws {
        let body = PageConversion(input: .product(key: "tb:item", itemRef: nil), platform: "taobao", spm: nil)
        let task = start(body)
        await eventually { self.conversions.count == 1 }
        rig.api.reply(0, TradeFixtures.fail(30101, [
            "auth_url": "https://auth.test", "state": "s", "auth_methods": ["web_code"],
        ]))
        await eventually { self.controller.state.dialog != nil }
        XCTAssertNil(rig.pending.peek()?["link_id"])
        controller.authorize()
        await eventually { !self.rig.api.calls(TradeOperations.bindUnion).isEmpty }
        rig.api.reply(1, TradeFixtures.ok(["status": "active"]))
        try await reply(nth: 1)
        let value = await task.value
        XCTAssertEqual(value, .jump(jumped: false, step: "scheme"))
        XCTAssertTrue(rig.opens().isEmpty)
        XCTAssertNil(rig.pending.peek())
        XCTAssertNotEqual(conversions.first?.idempotencyKey, conversions.last?.idempotencyKey)
        XCTAssertEqual(conversions.first?.body, conversions.last?.body)
        XCTAssertEqual(TradeFixtures.body(try XCTUnwrap(conversions.first)) as? [String: String], [
            "scene": "h5", "platform": "taobao", "installed": "unknown", "product_key": "tb:item",
        ])
    }
}

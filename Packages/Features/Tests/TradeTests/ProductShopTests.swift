import CouliNetwork
import Foundation
@testable import Trade
import XCTest

@MainActor
final class ProductShopTests: XCTestCase {
    private let operation = TradeOperations.openProductShop
    private let url = "https://shop.example.test/from-server?shop=1"
    private let auth: TradeObject = [
        "auth_url": "https://oauth.test/authorize?state=st1", "state": "st1", "auth_methods": ["sdk_token", "web_code"],
    ]

    private func product(platform: String = "taobao") -> TradeObject {
        var card = TradeFixtures.card(platform: platform)
        card["shop_name"] = "Shop"
        card["shop_entry"] = true
        card["shop_logo"] = "https://img.example.test/shop.png"
        card["shop_scores"] = [
            ["key": "serv", "value": "高"], ["key": "missing", "value": "s"],
            ["key": "desc", "value": "中"], ["key": "lgst", "value": " "],
            ["key": "serv", "value": "低"], ["key": "level", "value": "3.8"],
        ]
        return card
    }

    private func fixture() throws -> (PurchaseHarness, ProductShop.Entry) {
        let card = product()
        let shop = try XCTUnwrap(ProductShop(card)?.entry)
        let rig = PurchaseHarness(card: card)
        rig.controller.shopCurrent = { $0 == shop }
        return (rig, shop)
    }

    private func jump(_ step: TradeObject? = nil, expire: TimeInterval = 900) -> ApiResult {
        TradeFixtures.ok(["jump": [
            "primary": step ?? ["type": "universal_link", "value": url],
            "fallbacks": [], "expire_at": TradeFixtures.future(expire),
        ] as TradeObject])
    }

    private func reply(_ rig: PurchaseHarness, _ result: ApiResult, nth: Int = 0) async throws {
        await eventually { rig.api.calls(self.operation).count > nth }
        rig.api.reply(try XCTUnwrap(rig.api.index(of: operation, nth: nth)), result)
    }

    func testScoresFollowPlatformAndPreserveVerbatimValues() throws {
        let pdd = try XCTUnwrap(ProductShop(product(platform: "pdd")))
        XCTAssertEqual(pdd.logo?.lastPathComponent, "shop.png")
        XCTAssertEqual(pdd.scores.map(\.key), ["desc", "serv"])
        XCTAssertEqual(pdd.scores.map(\.value), ["中", "高"])
        let jd = try XCTUnwrap(ProductShop(product(platform: "jd")))
        XCTAssertNil(jd.logo)
        XCTAssertEqual(jd.scores.map(\.value), ["3.8"])
        let tb = try XCTUnwrap(ProductShop(product()))
        XCTAssertTrue(tb.scores.isEmpty)
        XCTAssertNil(tb.logo)
        var invalid = product(platform: "pdd")
        invalid["shop_logo"] = "https://u@img.example.test/shop"
        XCTAssertNil(ProductShop(invalid)?.logo)
    }

    func testNoEntryUnlessThisProductExplicitlyAllowsIt() throws {
        let card = product()
        XCTAssertNotNil(ProductShop(card)?.entry)
        let cases: [(String, Any)] = [
            ("shop_name", " "), ("shop_name", NSNull()), ("shop_entry", false), ("shop_entry", "true"),
            ("shop_entry", 1), ("shop_entry", NSNull()), ("availability", "off_shelf"),
            ("platform", "unknown"), ("product_key", NSNull()), ("product_key", "x/y"), ("rebate_basis", "no_rebate"),
        ]
        for (key, value) in cases {
            var changed = card
            changed[key] = value
            XCTAssertNil(ProductShop(changed)?.entry, "\(key) \(value)")
        }
        var absent = card
        absent["shop_entry"] = nil
        XCTAssertEqual(ProductShop(absent)?.name, "Shop")
        XCTAssertNil(ProductShop(absent)?.entry)
        let (rig, entry) = try fixture()
        rig.env.isBasic = true
        rig.controller.enterShop(entry)
        rig.env.isBasic = false
        rig.env.statuses[entry.platform] = "maintenance"
        rig.controller.enterShop(entry)
        rig.env.statuses[entry.platform] = "not_launched"
        rig.controller.enterShop(entry)
        rig.env.statuses[entry.platform] = "on"
        rig.controller.shopCurrent = nil
        rig.controller.enterShop(entry)
        awaitNoRequests(rig)
    }

    func testUsesAttributionEndpointWithoutTipsReportingOrPendingOrder() async throws {
        let (rig, entry) = try fixture()
        rig.ports.launchResults = [true]
        var pending = 0
        rig.controller.onJumpedOut = { _, _ in pending += 1 }
        rig.controller.enterShop(entry)
        rig.controller.enterShop(entry)
        rig.controller.buy(rig.env.card, spm: "detail")
        try await reply(rig, jump())
        await eventually { !rig.controller.transactionBusy && rig.ports.launched.count == 1 }
        let calls = rig.api.calls(operation)
        XCTAssertEqual(calls.count, 1)
        let call = try XCTUnwrap(calls.first)
        XCTAssertEqual(call.pathParams, ["product_key": "tb:milk"])
        XCTAssertEqual(TradeFixtures.body(call) as? [String: String],
                       ["platform": "taobao", "installed": "unknown", "item_ref": "ref-tb:milk"])
        XCTAssertNotNil(call.idempotencyKey)
        XCTAssertEqual(rig.ports.launched.first?.1, url)
        XCTAssertNil(rig.controller.current?.linkId)
        XCTAssertEqual(pending, 0)
        assertNoProductOpen(rig)
        rig.controller.buy(rig.env.card, spm: "detail")
        await eventually { rig.opens().count == 1 }
        XCTAssertEqual(rig.opens().first?.pathParams["link_id"], "L1")
        rig.controller.leave()
    }

    func testLoginReplaysShopOnceAndNeverConvertsTheProduct() async throws {
        let (rig, entry) = try fixture()
        rig.env.isLoggedIn = false
        rig.controller.enterShop(entry)
        XCTAssertEqual(rig.env.opened.first?.0, PurchaseRoutes.login)
        let key = try XCTUnwrap(rig.pending.peek()?["idempotency_key"] as? String)
        XCTAssertNil(rig.pending.peek()?["link_id"])
        XCTAssertTrue(rig.api.calls(operation).isEmpty)
        rig.env.isLoggedIn = true
        rig.controller.resumeAfterLogin()
        rig.controller.resumeAfterLogin()
        rig.ports.launchResults = [true]
        try await reply(rig, jump())
        await eventually { rig.ports.launched.count == 1 }
        XCTAssertNil(rig.pending.peek())
        XCTAssertEqual(rig.api.calls(operation).map(\.idempotencyKey), [key])
        assertNoProductOpen(rig)
    }

    func testAuthorizationUsesNewKeyAndReplaysShopOnly() async throws {
        let (rig, entry) = try fixture()
        rig.api.auto = {
            $0.operationId == TradeOperations.bindUnion
                ? TradeFixtures.ok(["platform": "taobao", "status": "active"]) : nil
        }
        rig.ports.launchResults = [true]
        rig.controller.enterShop(entry)
        try await reply(rig, TradeFixtures.fail(30101, auth))
        await eventually { rig.controller.state.dialog == .authSheet(platform: "taobao", busy: false) }
        rig.controller.authorize()
        try await reply(rig, jump(), nth: 1)
        await eventually { rig.ports.launched.count == 1 }
        let requests = rig.api.calls(operation)
        XCTAssertEqual(requests.count, 2)
        XCTAssertNotEqual(requests.first?.idempotencyKey, requests.last?.idempotencyKey)
        XCTAssertEqual(rig.webCode.calls, 1)
        XCTAssertNil(rig.pending.peek())
        assertNoProductOpen(rig)
    }

    func testDeclineSharesCounterWithBuyAndCannotDowngradeToPlainLink() async throws {
        let (rig, entry) = try fixture()
        for index in 0..<3 {
            rig.controller.enterShop(entry)
            try await reply(rig, TradeFixtures.fail(30101, auth), nth: index)
            await eventually { rig.controller.state.dialog != nil }
            if index < 2 {
                XCTAssertEqual(rig.controller.state.dialog, .authSheet(platform: "taobao", busy: false))
                rig.controller.dismissDialog()
            }
            XCTAssertTrue(rig.controller.requiresAttributedJump)
            XCTAssertEqual(rig.controller.state.dialog, .authDeclined(platform: "taobao", failed: false))
            rig.controller.buyWithoutRebate(rig.controller.state.dialogTicket)
            XCTAssertEqual(rig.api.calls(operation).count, index + 1)
            XCTAssertTrue(rig.ports.launched.isEmpty)
            if index < 2 {
                rig.controller.dismissDialog()
            }
        }
        rig.controller.retryPurchase(rig.controller.state.dialogTicket)
        try await reply(rig, TradeFixtures.fail(30101, auth), nth: 3)
        await eventually { rig.controller.state.dialog == .authSheet(platform: "taobao", busy: false) }
        assertNoProductOpen(rig)
        rig.controller.leave()
    }

    func testBlockedAndUnavailableNeverOfferUnattributedFallback() async throws {
        for code in [30153, 30146, 50303, 30141, 30148, 50001] {
            let (rig, entry) = try fixture()
            rig.controller.enterShop(entry)
            try await reply(rig, TradeFixtures.fail(code))
            await eventually { rig.controller.state.phase != .loading }
            if code == 30153 {
                XCTAssertEqual(rig.controller.state.dialog, .notice(textKey: "error.30153", traceId: nil,
                                                                    noRebate: false, contact: true, retry: false))
            } else {
                XCTAssertNil(rig.controller.state.dialog)
                XCTAssertEqual(rig.controller.state.toast?.key, "error.30146")
            }
            rig.controller.buyWithoutRebate(rig.controller.state.dialogTicket)
            XCTAssertEqual(rig.api.calls(operation).count, 1)
            XCTAssertTrue(rig.ports.launched.isEmpty)
            XCTAssertEqual(rig.env.card["availability"] as? String, "ok")
            assertNoProductOpen(rig)
        }
    }

    func testCancelledStaleAndMalformedPlansNeverJumpOrPatchQuote() async throws {
        for scenario in 0..<7 {
            let (rig, entry) = try fixture()
            var account = "first"
            rig.controller.jumpOrigin = { account }
            rig.controller.enterShop(entry)
            await eventually { rig.api.calls(self.operation).count == 1 }
            var result = jump()
            switch scenario {
            case 0: rig.controller.cancelLoading()
            case 1: rig.controller.shopCurrent = { _ in false }
            case 2: account = "second"
            case 3: result = jump(expire: -10)
            case 4: result = jump(["type": "scheme", "value": "other://shop"])
            case 5: result = TradeFixtures.ok(["new_final_price_fen": 1, "url": url])
            default: rig.controller.onBackground()
            }
            try await reply(rig, result)
            await settle()
            XCTAssertTrue(rig.ports.launched.isEmpty)
            XCTAssertTrue(rig.ports.browsed.isEmpty)
            XCTAssertEqual(rig.env.card["final_price_fen"] as? Int, 4678)
            assertNoProductOpen(rig)
        }
    }

    private func awaitNoRequests(_ rig: PurchaseHarness) {
        XCTAssertNil(rig.controller.current)
        XCTAssertTrue(rig.api.calls(operation).isEmpty)
        assertNoProductOpen(rig)
    }

    private func assertNoProductOpen(_ rig: PurchaseHarness) {
        XCTAssertTrue(rig.opens().isEmpty)
        XCTAssertTrue(rig.api.calls(TradeOperations.convertLink).isEmpty)
        XCTAssertTrue(rig.api.calls(TradeOperations.getTips).isEmpty)
        XCTAssertTrue(rig.api.calls(TradeOperations.markTipRead).isEmpty)
        XCTAssertTrue(rig.sink.events.isEmpty)
    }
}

extension ProductShopTests {
    func testQueuedClickRechecksVisibleDetailAndSourceBeforeNetwork() async throws {
        for scenario in 0..<3 {
            let (rig, entry) = try fixture()
            var account = "first"
            rig.controller.jumpOrigin = { account }
            rig.controller.enterShop(entry)
            switch scenario {
            case 0: rig.controller.shopCurrent = { _ in false }
            case 1: account = "second"
            default: rig.controller.cancelLoading()
            }
            await settle()
            XCTAssertTrue(rig.api.calls(operation).isEmpty)
            XCTAssertFalse(rig.controller.transactionBusy)
            assertNoProductOpen(rig)
        }
    }

    func testExpiredStoreCannotRequestAuthorizationOrShowStaleFailure() async throws {
        for scenario in 0..<2 {
            let (rig, entry) = try fixture()
            rig.controller.enterShop(entry)
            await eventually { rig.api.calls(self.operation).count == 1 }
            if scenario == 0 {
                rig.controller.shopCurrent = { _ in false }
            }
            try await reply(rig, TradeFixtures.fail(30101, auth))
            if scenario == 1 {
                await eventually { rig.controller.state.dialog != nil }
                rig.controller.shopCurrent = { _ in false }
                rig.controller.authorize()
            }
            await settle()
            XCTAssertNil(rig.controller.state.dialog)
            XCTAssertEqual(rig.webCode.calls, 0)
            XCTAssertNil(rig.pending.peek())
            XCTAssertEqual(rig.api.calls(operation).count, 1)
            assertNoProductOpen(rig)
        }
    }

    func testShopTimeoutKeepsOriginalIdempotencyKeyUnlessOwnershipLost() async throws {
        for expired in [false, true] {
            let (rig, entry) = try fixture()
            rig.controller.enterShop(entry)
            await eventually { rig.api.calls(self.operation).count == 1 }
            rig.sleeper.fire(8000)
            await eventually { rig.controller.state.phase == .timeout }
            if expired {
                rig.controller.shopCurrent = { _ in false }
            }
            rig.controller.retryAfterTimeout()
            if !expired {
                try await reply(rig, TradeFixtures.fail(30146, [:]), nth: 1)
                await eventually { rig.controller.state.phase == .idle }
            }
            await settle()
            let calls = rig.api.calls(operation)
            XCTAssertEqual(calls.count, expired ? 1 : 2)
            XCTAssertEqual(calls.first?.idempotencyKey, calls.last?.idempotencyKey)
            XCTAssertFalse(rig.controller.transactionBusy)
            assertNoProductOpen(rig)
            rig.controller.leave()
        }
    }
}

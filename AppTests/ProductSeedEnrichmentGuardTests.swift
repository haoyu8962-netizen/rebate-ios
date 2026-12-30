@testable import Couli
import Foundation
import Product
import ProductSearch
import Router
import Trade
import XCTest

/// 补取的字段条件，以及不该生效的响应：换号、离页、已下架、失败、伪数据、资格已改变。
@MainActor
final class ProductSeedEnrichmentGuardTests: ProductSeedEnrichmentCase {
    private typealias Network = WalletStubProtocol

    // MARK: - 字段条件

    /// 券额为正，且券额与券后价都与页面一致，才知道到期时间说的是同一张券。
    func testCouponEndNeedsSamePositiveCouponAndDeal() async throws {
        let flow = try makeFlow()
        let cases = [
            SeedCase("券额不同", fresh: ["coupon_fen": 900]),
            SeedCase("券后价不同", fresh: ["final_price_fen": 4578]),
            SeedCase("补取没有券额", fresh: ["coupon_fen": NSNull()]),
            SeedCase("两边都无券", seed: ["coupon_fen": 0, "price_fen": 4678]),
            SeedCase("两边券额都未知", seed: ["coupon_fen": NSNull()]),
        ]
        for item in cases {
            let seed = try SeedSample.seed(item.seed)
            let detail = try await flow.open(seed)
            try await flow.enrich(detail, with: SeedSample.fresh(of: seed, item.fresh), item.name)
            XCTAssertNil(try detail.card()["coupon_end_at"] as? String, item.name)
            try assertOriginalKept(detail, seed, item.name)
            detail.page.onBack()
        }
    }

    /// 价格待补齐时，即使数字碰巧相同也不补到期时间。
    func testCouponEndIsNotAddedWhilePriceIsPending() async throws {
        let flow = try makeFlow()
        let seed = try SeedSample.seed()
        let detail = try await flow.open(seed)
        detail.page.controller.updateProduct { $0.merging([CardPatch.pricePendingKey: true]) { $1 } }
        let before = try detail.card()
        XCTAssertTrue(CardPatch.pricePending(before), "前提：价格待补齐")
        let request = try await flow.heldGet(detail)
        flow.answer(request, SeedSample.fresh(of: seed))
        await authResetDrain()
        XCTAssertNil(try detail.card()["coupon_end_at"] as? String)
        try assertOriginalKept(detail, before, "价格待补齐")
    }

    /// 进店只认布尔真，而且页面上要有店名。店名本身不在可补的范围内。
    func testShopEntryNeedsBooleanTrueAndUsableName() async throws {
        let flow = try makeFlow()
        let cases = [
            SeedCase("false", fresh: ["shop_entry": false]),
            SeedCase("字符串 true", fresh: ["shop_entry": "true"]),
            SeedCase("数字 1", fresh: ["shop_entry": 1]),
            SeedCase("null", fresh: ["shop_entry": NSNull()]),
            SeedCase("没有店名", seed: ["shop_name": NSNull()]),
            SeedCase("空白店名", seed: ["shop_name": "  "]),
            SeedCase("只有补取卡有店名", seed: ["shop_name": NSNull()], fresh: ["shop_name": "乳品生活旗舰店"]),
        ]
        for item in cases {
            let seed = try SeedSample.seed(item.seed)
            let detail = try await flow.open(seed)
            try await flow.enrich(detail, with: SeedSample.fresh(of: seed, item.fresh), item.name)
            let entry = try detail.card()["shop_entry"]
            XCTAssertFalse(isTrue(entry), item.name)
            XCTAssertFalse(entry is String, "\(item.name)：不写入非布尔值")
            XCTAssertEqual(detail.page.shop?.available, false, "\(item.name)：没有进店入口")
            try assertOriginalKept(detail, seed, item.name)
            detail.page.onBack()
        }
    }

    // MARK: - 迟到

    func testLateReplyAfterLeavingIsDropped() async throws {
        try await checkLate("离页") { flow, detail in
            detail.page.onBack()
            XCTAssertTrue(flow.router.path.isEmpty, "前提：已离开")
        }
    }

    func testLateReplyAfterAccountSwitchIsDropped() async throws {
        try await checkLate("换号") { flow, _ in try flow.signIn(as: "user-b") }
    }

    func testLateReplyAfterSameAccountSignsInAgainIsDropped() async throws {
        try await checkLate("同账号重新登录") { flow, _ in try flow.signIn(as: "user-a") }
    }

    func testLateReplyAfterConsentWithdrawnIsDropped() async throws {
        try await checkLate("撤回同意") { flow, _ in flow.app.privacy.withdraw() }
    }

    func testLateReplyAfterProductLosesRebateElsewhereIsDropped() async throws {
        try await checkLate("本次会话已知无返利") { flow, detail in
            let updates = try XCTUnwrap(flow.clipboard.productUpdates())
            try updates.rememberEntry(SeedSample.seed(["rebate_basis": "no_rebate"]))
            XCTAssertEqual(detail.snapshot.notice?.reason, .noRebate, "前提：页面已转为无返利")
        }
    }

    func testLateReplyAfterPurchaseFindsOffShelfIsDropped() async throws {
        try await checkLate("购买复核下架") { flow, detail in
            try flow.buy(detail)
            try await Network.release(flow.heldOpen(), with: .envelope(code: 30141, data: "{}", headers: [:]))
            await authResetWait { detail.snapshot.notice != nil }
            XCTAssertEqual(detail.snapshot.notice?.reason, .offShelf, "前提：页面已下架")
        }
    }

    private func checkLate(
        _ why: String, line: UInt = #line, _ change: (SeedFlow, SeededDetail) async throws -> Void
    ) async throws {
        let flow = try makeFlow()
        let seed = try SeedSample.seed()
        let detail = try await flow.open(seed)
        let request = try await flow.heldGet(detail, line: line)
        try await change(flow, detail)
        await settle()
        let before = detail.snapshot
        flow.answer(request, SeedSample.fresh(of: seed))
        await authResetDrain()
        let after = detail.snapshot
        assertSame(after.product ?? [:], before.product ?? [:], why, line: line)
        XCTAssertEqual(after.phase, before.phase, why, line: line)
        XCTAssertEqual(after.notice, before.notice, why, line: line)
        XCTAssertNil(after.error, why, line: line)
        XCTAssertEqual(flow.gets(detail), 1, "\(why)：不重取", line: line)
    }

    // MARK: - 不可用的响应

    /// 失败静默，页面留在种子的正常态。断连会触发网络层自己的重试，放在最后。
    func testFailedEnrichmentLeavesSeedUsable() async throws {
        let replies: [(String, Network.Reply)] = [
            ("下架错误码", .envelope(code: 30141, data: "{}", headers: [:])),
            ("信息失效", .envelope(code: 30143, data: "{}", headers: [:])),
            ("服务错误", .envelope(code: 50001, data: "{}", headers: [:])),
            ("限流", .envelope(code: 42901, data: "{}", headers: ["Retry-After": "5"])),
            ("断连", .disconnect),
        ]
        try await checkRejected(replies)
    }

    func testReplyForAnotherOrMissingProductIsIgnored() async throws {
        let flow = try makeFlow()
        let seed = try SeedSample.seed()
        let fresh = SeedSample.fresh(of: seed)
        try await checkRejected([
            ("另一商品", flow.envelope(fresh.merging(["product_key": SeedSample.siblingKey]) { $1 })),
            ("另一平台", flow.envelope(fresh.merging(["platform": "jd"]) { $1 })),
            ("没有商品键", flow.envelope(fresh.filter { $0.key != "product_key" })),
            ("没有平台", flow.envelope(fresh.filter { $0.key != "platform" })),
            ("空对象", flow.envelope([:] as TradeObject)),
            ("数组", flow.envelope([fresh])),
            ("null", .envelope(code: 0, data: "null", headers: [:])),
        ], in: flow)
    }

    /// 补取卡自己已不可推广：不混入它的内容，也不由静默补取改写页面的可购状态。
    func testIneligibleReplyIsIgnored() async throws {
        let flow = try makeFlow()
        let seed = try SeedSample.seed()
        try await checkRejected([
            ("已下架", flow.envelope(SeedSample.fresh(of: seed, ["availability": "off_shelf"]))),
            ("无返利", flow.envelope(SeedSample.fresh(of: seed, [
                "rebate_basis": "no_rebate", "rebate_min_fen": 0, "rebate_max_fen": 0,
                "cta": ["text_key": "btn.buy.no_rebate"],
            ]))),
        ], in: flow)
    }

    /// 类型不对的字段不能原样写进页面。
    func testMalformedDetailFieldsAreNotCopied() async throws {
        let flow = try makeFlow()
        let seed = try SeedSample.seed()
        let detail = try await flow.open(seed)
        let bad: TradeObject = [
            "images": "https://img.example.test/a.png", "shop_logo": 7, "shop_scores": ["key": "desc"],
            "sales_text": 100, "shop_entry": "true", "coupon_end_at": 123,
        ]
        let request = try await flow.heldGet(detail)
        flow.answer(request, SeedSample.fresh(of: seed, bad))
        await authResetDrain()
        let card = try detail.card()
        for (key, value) in bad {
            XCTAssertNotEqual(card[key] as? NSObject, value as? NSObject, "\(key) 类型不对")
        }
        try assertOriginalKept(detail, seed, "伪字段")
        assertNormal(detail, "伪字段")
    }

    private func checkRejected(
        _ replies: [(String, Network.Reply)], in existing: SeedFlow? = nil, line: UInt = #line
    ) async throws {
        let flow = try existing ?? makeFlow()
        let seed = try SeedSample.seed()
        for (name, reply) in replies {
            let detail = try await flow.open(seed)
            let request = try await flow.heldGet(detail, line: line)
            Network.release(request.id, with: reply)
            await authResetDrain()
            try assertSame(detail.card(line: line), seed, name, line: line)
            assertNormal(detail, name, line: line)
            try assertNoPurchaseWork(flow, detail, line: line)
            detail.page.onBack()
        }
    }
}

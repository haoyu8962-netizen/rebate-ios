import CouliNetwork
import Foundation
import ProductSearch
import Trade
import XCTest

/// 券有效期（coupon_end_at）只属于它对应的那张券。改价或券失效后不能留着旧期限，补齐到同一报价的新券才换上新期限；
/// 同一登录会话里打开的其他页面跟着一起变。只用公开入口，不发请求。
@MainActor
final class CouponExpiryQuoteGuardTests: XCTestCase {
    private static let oldEnd = "2027-01-10T23:59:59+08:00"
    private static let newEnd = "2027-02-20T23:59:59+08:00"
    private static let latestEnd = "2027-03-15T23:59:59+08:00"
    private static let t0 = "2026-12-26T10:00:00+08:00"
    private static let t1 = "2026-12-26T10:01:00+08:00"
    private static let t2 = "2026-12-26T10:02:00+08:00"

    // MARK: - 写回

    func testPriceChangeClearsOldExpiry() {
        let changed = CardPatch.apply(card(), open(price: 5178))
        XCTAssertTrue(changed["coupon_fen"] is NSNull, "前提：券额未知")
        assertEnd(changed, nil, "改价")
    }

    /// 到手价没变，券失效仍说明原来那张券不能用了。
    func testCouponGoneClearsOldExpiryEvenAtTheSamePrice() {
        for price in [4678, 5178] {
            let gone = CardPatch.apply(card(), open(price: price, ["availability": "coupon_gone"]))
            XCTAssertTrue(gone["coupon_fen"] is NSNull, "前提：券额未知 \(price)")
            assertEnd(gone, nil, "券失效 \(price)")
        }
    }

    func testRebateOnlyOrLinkOnlyChangeKeepsExpiry() {
        let cases: [(String, TradeObject)] = [
            ("只换链接", open(price: 4678, ["new_link_id": "L2"])),
            ("只改返利", open(price: 4678, ["new_rebate_min_fen": 100, "new_rebate_max_fen": 200])),
            ("只换取价时间", open(price: 4678)),
        ]
        for (name, data) in cases {
            let patched = CardPatch.bump(CardPatch.apply(card(), data))
            assertEnd(patched, Self.oldEnd, name)
            // 改返利后的补取可能碰到另一张券。当前券额已知，不补券，也就不能换期限。
            let other = card(price: 4678, coupon: 700, end: Self.newEnd)
            let filled = fill(patched, other)
            XCTAssertEqual(filled["coupon_fen"] as? Int, 1000, name)
            assertEnd(filled, Self.oldEnd, name + "，补取到另一张券")
            assertEnd(fill(patched, card(end: nil)), Self.oldEnd, name + "，补取没有期限")
        }
    }

    // MARK: - 补齐

    func testMatchingRefetchBringsTheNewCouponExpiry() {
        let ends = [Self.newEnd, "2027-02-20T15:59:59Z", "2027-02-20T23:59:59.000+08:00"]
        for availability in ["ok", "coupon_gone"] {
            for end in ends {
                let filled = fill(pending(availability), card(price: 5178, coupon: 500, end: end))
                XCTAssertEqual(filled["coupon_fen"] as? Int, 500, "前提：已补齐")
                XCTAssertFalse(CardPatch.pricePending(filled), "前提：已补齐")
                assertEnd(filled, end, availability + " " + end)
            }
        }
    }

    /// 新券金额与旧券恰好相同，也要用新券的期限。
    func testReplacementCouponWithTheSameAmountUsesItsOwnExpiry() {
        let gone = CardPatch.bump(CardPatch.apply(card(), open(price: 4678, ["availability": "coupon_gone"])))
        assertEnd(fill(gone, card(end: Self.newEnd)), Self.newEnd, "同额新券")
        assertEnd(fill(gone, card(end: nil)), nil, "同额新券没有期限")
    }

    func testUnusableRefetchCarriesNeitherOldNorNewExpiry() {
        let good = card(price: 5178, coupon: 500, end: Self.newEnd)
        let cases: [(String, TradeObject)] = [
            ("没有期限", good.filter { $0.key != "coupon_end_at" }),
            ("期限为 null", good.merging(["coupon_end_at": NSNull()]) { $1 }),
            ("期限为空", good.merging(["coupon_end_at": ""]) { $1 }),
            ("期限不是时间", good.merging(["coupon_end_at": "tomorrow"]) { $1 }),
            ("期限没有时区", good.merging(["coupon_end_at": "2027-02-20 23:59:59"]) { $1 }),
            ("期限不是文字", good.merging(["coupon_end_at": 1_803_000_000]) { $1 }),
            ("价格不同", card(price: 5000, coupon: 500, end: Self.newEnd)),
            ("价格未知", good.merging(["final_price_fen": NSNull()]) { $1 }),
            ("别的商品", good.merging(["product_key": "tb:other"]) { $1 }),
            ("别的平台", good.merging(["platform": "jd"]) { $1 }),
            ("没有券", good.merging(["coupon_fen": 0, "price_fen": 5178]) { $1 }),
            ("券额未知", good.merging(["coupon_fen": NSNull()]) { $1 }),
        ]
        for availability in ["ok", "coupon_gone"] {
            for (name, fresh) in cases {
                assertEnd(fill(pending(availability), fresh), nil, availability + " " + name)
            }
        }
    }

    /// 之后又写入了新的购买结果，先前发出的补取不能带来期限；对得上的那次仍然可以。
    func testOutdatedRefetchCannotSetExpiry() {
        let first = pending("coupon_gone")
        let late = CardPatch.fill(expected: CardPatch.revision(first))
        let second = CardPatch.bump(CardPatch.apply(first, open(price: 5178, ["new_link_id": "L3"])))
        let fresh = card(price: 5178, coupon: 500, end: Self.newEnd)
        assertEnd(late(second, fresh), nil, "过期版本")
        assertEnd(fill(second, fresh), Self.newEnd, "当前版本")

        let filled = CardPatch.bump(fill(second, fresh))
        assertEnd(late(filled, card(price: 5178, coupon: 500, end: Self.latestEnd)), Self.newEnd, "补齐后的过期版本")
    }

    // MARK: - 同会话的其他页面

    func testOtherPageDropsOldExpiryThenShowsTheReplacement() throws {
        let updates = ProductSessionUpdates()
        let buyer = page(updates, card())
        let other = page(updates, card())
        defer {
            buyer.leave()
            other.leave()
        }
        buy(buyer, open(price: 5178, ["availability": "coupon_gone"]))
        XCTAssertEqual(try price(other), 5178, "前提：报价已同步")
        try assertEnd(shown(buyer), nil, "购买页待补齐")
        try assertEnd(shown(other), nil, "另一页待补齐")
        // 此时才带着旧报价打开的页面
        let late = page(updates, card())
        defer { late.leave() }
        try assertEnd(shown(late), nil, "后打开的页面待补齐")

        try complete(buyer, card(price: 5178, coupon: 500, end: Self.newEnd))
        let reopened = page(updates, card())
        defer { reopened.leave() }
        for (name, controller) in [("购买页", buyer), ("另一页", other), ("后打开的页面", late), ("重开的页面", reopened)] {
            let product = try shown(controller)
            XCTAssertEqual(product["coupon_fen"] as? Int, 500, name)
            assertEnd(product, Self.newEnd, name)
        }
    }

    func testOtherPageShowsNoExpiryWhenTheNewCouponHasNone() throws {
        let updates = ProductSessionUpdates()
        let buyer = page(updates, card())
        let other = page(updates, card())
        defer {
            buyer.leave()
            other.leave()
        }
        buy(buyer, open(price: 5178, ["availability": "coupon_gone"]))
        try complete(buyer, card(price: 5178, coupon: 500, end: nil))
        let reopened = page(updates, card())
        defer { reopened.leave() }
        for (name, controller) in [("购买页", buyer), ("另一页", other), ("重开的页面", reopened)] {
            let product = try shown(controller)
            XCTAssertEqual(product["coupon_fen"] as? Int, 500, name)
            assertEnd(product, nil, name)
        }
    }

    /// 到手价和券额都与原来相同，只有期限不同，也要同步过去。
    func testSameAmountReplacementReachesTheOtherPage() throws {
        let updates = ProductSessionUpdates()
        let buyer = page(updates, card())
        let other = page(updates, card())
        defer {
            buyer.leave()
            other.leave()
        }
        buy(buyer, open(price: 4678, ["availability": "coupon_gone"]))
        try complete(buyer, card(end: Self.newEnd))
        XCTAssertEqual(try shown(other)["coupon_fen"] as? Int, 1000, "前提：券额已补齐")
        try assertEnd(shown(buyer), Self.newEnd, "购买页")
        try assertEnd(shown(other), Self.newEnd, "另一页")
    }

    /// 识别进来的页面本来就没有期限。它只改了返利或链接，不能把另一页同一张券的期限剥掉。
    func testUnchangedCouponKeepsExpiryWhenThePurchasingPageHasNone() throws {
        let changes: [(String, TradeObject)] = [
            ("只改返利", ["new_rebate_min_fen": 100, "new_rebate_max_fen": 200]),
            ("只换链接", ["new_link_id": "L2"]),
        ]
        for (name, change) in changes {
            let updates = ProductSessionUpdates()
            let buyer = page(updates, card(end: nil))
            let other = page(updates, card())
            defer {
                buyer.leave()
                other.leave()
            }
            buy(buyer, open(price: 4678, change))
            let product = try shown(other)
            XCTAssertEqual(product["quoted_at"] as? String, Self.t1, "前提：\(name)已同步")
            XCTAssertEqual(product["rebate_max_fen"] as? Int, change["new_rebate_max_fen"] as? Int ?? 234, name)
            assertEnd(product, Self.oldEnd, name)
            let reopened = page(updates, card())
            defer { reopened.leave() }
            try assertEnd(shown(reopened), Self.oldEnd, name + "，重开的页面")
        }
    }

    /// 另一页已取得更新的报价和新券。先前那次复核和它的补取再回来，都不能改动新券的期限。
    func testLateOlderQuoteCannotReplaceTheNewerExpiry() throws {
        let updates = ProductSessionUpdates()
        let slow = page(updates, card())
        let quick = page(updates, card())
        defer {
            slow.leave()
            quick.leave()
        }
        buy(quick, open(price: 4990, at: Self.t2, ["availability": "coupon_gone"]))
        try complete(quick, card(price: 4990, coupon: 600, end: Self.latestEnd))
        buy(slow, open(price: 5178, ["availability": "coupon_gone"]))
        for step in ["迟到的复核", "迟到的补取"] {
            for (name, controller) in [("原发起页", slow), ("较新的页面", quick)] {
                let product = try shown(controller)
                XCTAssertEqual(product["final_price_fen"] as? Int, 4990, step + name)
                XCTAssertEqual(product["coupon_fen"] as? Int, 600, step + name)
                assertEnd(product, Self.latestEnd, step + name)
            }
            try complete(slow, card(price: 5178, coupon: 500, end: Self.newEnd))
        }
    }

    /// 服务端更晚给出的报价自带期限，较早的购买复核不能覆盖它。
    func testEarlierPurchaseDoesNotTouchAFresherServerCard() throws {
        let updates = ProductSessionUpdates()
        let buyer = page(updates, card())
        defer { buyer.leave() }
        buy(buyer, open(price: 5178, ["availability": "coupon_gone"]))
        try complete(buyer, card(price: 5178, coupon: 500, end: Self.newEnd))
        let fresher = page(updates, card(price: 4990, coupon: 600, end: Self.latestEnd, at: Self.t2))
        defer { fresher.leave() }
        XCTAssertEqual(try price(fresher), 4990)
        try assertEnd(shown(fresher), Self.latestEnd, "更晚的服务端报价")
    }
}

// MARK: - 步骤

extension CouponExpiryQuoteGuardTests {
    private func card(
        price: Int = 4678, coupon: Int = 1000, end: String? = oldEnd, at quoted: String = t0
    ) -> TradeObject {
        var card: TradeObject = [
            "product_key": "tb:milk", "item_ref": "ref-milk", "platform": "taobao", "title": "milk",
            "price_fen": price + coupon, "coupon_fen": coupon, "final_price_fen": price,
            "est_net_price_fen": price - 123, "rebate_min_fen": 123, "rebate_max_fen": 234,
            "rebate_basis": "normal", "benefit_tags": ["有券"], "link_id": "L1", "quoted_at": quoted,
            "cta": ["text_key": "btn.buy.coupon"], "availability": "ok",
            "disclaimer_keys": ["price_basis", "rebate_estimate"],
        ]
        card["coupon_end_at"] = end
        return card
    }

    /// open 响应里与报价有关的字段。
    private func open(price: Int, at quoted: String = t1, _ changes: TradeObject = [:]) -> TradeObject {
        let data: TradeObject = [
            "availability": "ok", "price_changed": price != 4678, "new_final_price_fen": price,
            "new_link_id": NSNull(), "new_rebate_min_fen": 123, "new_rebate_max_fen": 234, "quoted_at": quoted,
        ]
        return data.merging(changes) { $1 }
    }

    /// 改价后等待补齐的卡。
    private func pending(_ availability: String) -> TradeObject {
        CardPatch.bump(CardPatch.apply(card(), open(price: 5178, ["availability": availability])))
    }

    private func fill(_ current: TradeObject, _ fresh: TradeObject) -> TradeObject {
        CardPatch.fill(expected: CardPatch.revision(current))(current, fresh)
    }

    private func page(_ updates: ProductSessionUpdates, _ product: TradeObject) -> ProductDetailController {
        let controller = ProductDetailController(
            api: SilentApi(), platform: "taobao", productKey: "tb:milk", itemRef: nil,
            productUpdates: updates, context: { [:] }
        )
        controller.startSeeded(product)
        return controller
    }

    private func buy(_ controller: ProductDetailController, _ data: TradeObject) {
        controller.updateProduct { CardPatch.bump(CardPatch.apply($0, data)) }
    }

    private func complete(_ controller: ProductDetailController, _ fresh: TradeObject) throws {
        let fill = try CardPatch.fill(expected: CardPatch.revision(shown(controller)))
        controller.updateProduct { fill($0, fresh) }
    }

    private func shown(
        _ controller: ProductDetailController, file: StaticString = #filePath, line: UInt = #line
    ) throws -> TradeObject {
        try XCTUnwrap(controller.snapshot.product, file: file, line: line)
    }

    private func price(_ controller: ProductDetailController) throws -> Int? {
        try shown(controller)["final_price_fen"] as? Int
    }

    /// 没有期限时，字段缺失与 null 等价（契约），其他任何值都算残留。
    private func assertEnd(
        _ card: TradeObject, _ expected: String?, _ message: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let value = card["coupon_end_at"].flatMap { $0 is NSNull ? nil : $0 }
        if let expected {
            XCTAssertEqual(value as? String, expected, message, file: file, line: line)
        } else {
            XCTAssertNil(value, message, file: file, line: line)
        }
    }
}

/// 这些用例都不该发请求。
private final class SilentApi: SearchApi {
    func send(_: ApiCall, isValid _: @escaping @Sendable () -> Bool) async -> ApiResult {
        XCTFail("不应发出请求")
        return .localReject(reason: "test")
    }

    func send(
        _: ApiCall, isValid _: @escaping @Sendable () -> Bool, expected _: RequestOwnership?
    ) async -> ApiResult {
        XCTFail("不应发出请求")
        return .localReject(reason: "test")
    }
}

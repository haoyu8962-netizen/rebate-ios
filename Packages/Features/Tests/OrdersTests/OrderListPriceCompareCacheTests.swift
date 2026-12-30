import CouliNetwork
import OrderCore
import XCTest

/// 列表行的 is_price_compare 经真实执行器：断网缓存读回（TECH-20）与详情返回只替换那一行（G17）。假服务，不连网。
@MainActor
final class OrderListPriceCompareCacheTests: XCTestCase {
    private struct Change {
        let before: String
        let detail: String
        let after: Bool?
    }

    private var env = FakeOrderEnv()

    override func setUp() async throws {
        env = FakeOrderEnv()
    }

    private func make(cache: OrderCacheStore? = nil) -> OrderListController {
        OrderListController(api: makeOrdersClient(), gate: OrderRateGate(), env: env, cache: cache)
    }

    /// `flag` 是 JSON 字面量；nil = 不带这个字段。
    private func row(_ id: String, _ flag: String?) -> String {
        let base = OrderFixtures.row(id)
        return flag.map { String(base.dropLast()) + ",\"is_price_compare\":\($0)}" } ?? base
    }

    private func flags(_ list: OrderListController) -> [Bool?] {
        list.snapshot.items.map { OrderJSON.encode($0)["is_price_compare"] as? Bool }
    }

    func testOfflineCacheKeepsEachRowFlag() async {
        let cache = OrderCacheStore(root: temporaryDirectory())
        let page = OrderFixtures.page([row("o1", "true"), row("o2", "false"), row("o3", "null"), row("o4", nil)])
        OrdersStub.install { _ in OrderFixtures.ok(page) }
        let online = make(cache: cache)
        online.start()
        await eventually { online.snapshot.phase == .content }

        OrdersStub.install { _ in .offline }
        let offline = make(cache: cache)
        offline.start()
        await eventually { offline.snapshot.phase == .stale }
        XCTAssertEqual(offline.snapshot.items.map(\.orderId), ["o1", "o2", "o3", "o4"])
        XCTAssertEqual(flags(offline), [true, false, nil, nil])
    }

    /// 详情的值是新值：能加上标识，也能撤掉（false / null）；另一行不动，不额外请求列表。
    func testDetailReplacesFlagOfItsRowOnly() async throws {
        let cases = [
            Change(before: "false", detail: "true", after: true),
            Change(before: "true", detail: "false", after: false),
            Change(before: "true", detail: "null", after: nil),
        ]
        for item in cases {
            let page = OrderFixtures.page([row("o1", "true"), row("o2", item.before)])
            OrdersStub.install { _ in OrderFixtures.ok(page) }
            let list = make()
            list.start()
            await eventually { list.snapshot.phase == .content }
            let text = OrderFixtures.detail("o2", priceCompare: item.detail)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            list.replaceRow(with: try XCTUnwrap(OrderJSON.detail(object)))
            XCTAssertEqual(flags(list), [true, item.after], "\(item.before) → 详情 \(item.detail)")
            XCTAssertEqual(OrdersStub.requests("/v1/orders").count, 1, "不额外请求列表")
        }
    }
}

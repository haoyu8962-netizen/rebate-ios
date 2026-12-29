import CouliNetwork
import OrderCore
@testable import Orders
import XCTest

/// 订单列表的断网缓存（TECH-20、G10）与详情返回只替换那一行（G17）。
@MainActor
final class OrderListCacheTests: XCTestCase {
    private var env = FakeOrderEnv()

    override func setUp() async throws {
        env = FakeOrderEnv()
    }

    private func make(cache: OrderCacheStore? = nil) -> OrderListController {
        OrderListController(api: makeOrdersClient(), gate: OrderRateGate(), env: env, cache: cache)
    }

    // MARK: - TECH-20

    func testStaleCacheOnlyForDefaultViewTransportFailure() async {
        let cache = OrderCacheStore(root: temporaryDirectory())
        OrdersStub.install { _ in OrderFixtures.ok(OrderFixtures.page([OrderFixtures.row("o1")])) }
        let online = make(cache: cache)
        online.start()
        await eventually { online.snapshot.phase == .content }

        OrdersStub.install { _ in .offline }
        let offline = make(cache: cache)
        offline.start()
        await eventually { offline.snapshot.phase == .stale }
        XCTAssertEqual(offline.snapshot.items.map(\.orderId), ["o1"])
        XCTAssertEqual(offline.snapshot.staleAt, env.nowMs)
        XCTAssertFalse(offline.loadMore(), "stale 状态下不能翻页")

        offline.setGroup("credited")
        await eventually { offline.snapshot.phase == .error }
        XCTAssertEqual(offline.snapshot.error?.actionRaw, OrderErrorKind.networkError, "带筛选查询失败不用缓存")

        OrdersStub.install { _ in OrderFixtures.fail(50001) }
        let server = make(cache: cache)
        server.start()
        await eventually { server.snapshot.phase == .error }
        XCTAssertEqual(server.snapshot.error?.actionRaw, OrderErrorKind.errorTrace6, "5xxxx 不用缓存")
        XCTAssertTrue(errorText(server.snapshot.error).contains("123456"))

        // 换账号：新账号断网看到的是网络错误态，不是旧账号的数据
        env.account = "user-b"
        cache.reconcileOwner(account: "user-b")
        OrdersStub.install { _ in .offline }
        let other = make(cache: cache)
        other.start()
        await eventually { other.snapshot.phase == .error }
        XCTAssertEqual(other.snapshot.error?.actionRaw, OrderErrorKind.networkError)
    }

    func testRefreshSuccessClearsStale() async {
        let cache = OrderCacheStore(root: temporaryDirectory())
        OrdersStub.install { _ in OrderFixtures.ok(OrderFixtures.page([OrderFixtures.row("o1")])) }
        let online = make(cache: cache)
        online.start()
        await eventually { online.snapshot.phase == .content }
        OrdersStub.install { _ in .offline }
        let list = make(cache: cache)
        list.start()
        await eventually { list.snapshot.phase == .stale }
        OrdersStub.install { _ in OrderFixtures.ok(OrderFixtures.page([OrderFixtures.row("o2")])) }
        list.refresh()
        await eventually { list.snapshot.phase == .content }
        XCTAssertNil(list.snapshot.staleAt, "刷新成功后提示条消失")
        XCTAssertEqual(cache.readList(account: "user-a", scope: "self")?.data.items.map(\.orderId), ["o2"], "缓存更新")
    }

    // MARK: - G17

    func testReplaceRowOnlyReplacesThatRow() async throws {
        OrdersStub.install { _ in
            OrderFixtures.ok(OrderFixtures.page([OrderFixtures.row("o1"), OrderFixtures.row("o2")]))
        }
        let list = make()
        list.start()
        await eventually { list.snapshot.phase == .content }
        list.replaceRow(with: try detail(OrderFixtures.detail("o2", status: "WAITING")))
        XCTAssertEqual(list.snapshot.items.map(\.displayStatusRaw), ["PAID", "WAITING"])
        XCTAssertEqual(OrdersStub.requests("/v1/orders").count, 1, "不额外请求列表")
    }

    /// 实返与扣回取详情的（BR-TEXT-02）：替换后的行与服务端列表直接下发的行完全相同，旧行的金额不留下。
    func testReplacedRowEqualsServerListRow() async throws {
        let before = OrderFixtures.row("o1", status: "WAITING")
        let credited = OrderFixtures.row("o1", status: "CREDITED", actual: "300")
        // WAITING → CREDITED；详情没有扣回时给 null 或 0，都不出扣回
        for none in ["null", "0"] {
            try await assertReplaced(
                before, with: OrderFixtures.detail("o1", status: "CREDITED", actual: "300", clawback: none),
                equals: credited, shows: "实返 ¥3，已结算"
            )
        }
        // 已结算的行再打开一次：结果不变
        try await assertReplaced(
            credited, with: OrderFixtures.detail("o1", status: "CREDITED", actual: "300", clawback: "0"),
            equals: credited, shows: "实返 ¥3，已结算"
        )
        let part = OrderFixtures.row("o1", status: "CREDITED_PART_CLAWED", actual: "200", clawback: "100")
        try await assertReplaced(
            credited,
            with: OrderFixtures.detail("o1", status: "CREDITED_PART_CLAWED", actual: "200", clawback: "100"),
            equals: part, shows: "实返 ¥2，已结算（部分扣回 ¥1）"
        )
        // 全额扣回：详情的实返为 null，旧行的 200 不留下
        try await assertReplaced(
            part, with: OrderFixtures.detail("o1", status: "CLAWED_BACK", clawback: "300"),
            equals: OrderFixtures.row("o1", status: "CLAWED_BACK", clawback: "300"),
            shows: "扣回 -¥3，已扣回"
        )
    }

    func testCreditedRowKeepsZeroActual() async throws {
        try await assertReplaced(
            OrderFixtures.row("o1", status: "WAITING"),
            with: OrderFixtures.detail("o1", status: "CREDITED", actual: "0", clawback: "null"),
            equals: OrderFixtures.row("o1", status: "CREDITED", actual: "0"),
            shows: "实返 ¥0，已结算"
        )
    }

    func testClawedBackRowOmitsNullActualAndZeroClawback() async throws {
        try await assertReplaced(
            OrderFixtures.row("o1", status: "CREDITED_PART_CLAWED", actual: "200", clawback: "100"),
            with: OrderFixtures.detail("o1", status: "CLAWED_BACK", actual: "null", clawback: "0"),
            equals: OrderFixtures.row("o1", status: "CLAWED_BACK"),
            shows: nil
        )
    }

    func testReplacedShareRowShowsPromoAmount() async throws {
        try await assertReplaced(
            OrderFixtures.row("o1", status: "WAITING", masked: "37****01"),
            with: OrderFixtures.detail("o1", status: "CREDITED", masked: "37****01", actual: "300", clawback: "0"),
            equals: OrderFixtures.row("o1", status: "CREDITED", masked: "37****01", actual: "300"),
            shows: "推广收益 ¥3，已结算"
        )
    }

    /// 断网缓存带上列表行的两个金额。
    func testStaleListKeepsAmounts() async {
        let cache = OrderCacheStore(root: temporaryDirectory())
        OrdersStub.install { _ in
            OrderFixtures.ok(OrderFixtures.page([
                OrderFixtures.row("o1", status: "CREDITED_PART_CLAWED", actual: "200", clawback: "100"),
                OrderFixtures.row("o2", status: "CREDITED", actual: "300"),
            ]))
        }
        let online = make(cache: cache)
        online.start()
        await eventually { online.snapshot.phase == .content }
        OrdersStub.install { _ in .offline }
        let offline = make(cache: cache)
        offline.start()
        await eventually { offline.snapshot.phase == .stale }
        XCTAssertEqual(offline.snapshot.items.map(\.actualFen), [200, 300])
        XCTAssertEqual(offline.snapshot.items.map(\.clawbackFen), [100, nil])
    }

    private func assertReplaced(
        _ before: String, with detailJSON: String, equals serverRow: String, shows expected: String?,
        line: UInt = #line
    ) async throws {
        OrdersStub.install { _ in OrderFixtures.ok(OrderFixtures.page([before])) }
        let list = make()
        list.start()
        await eventually { list.snapshot.phase == .content }
        list.replaceRow(with: try detail(detailJSON))
        let row = try XCTUnwrap(list.snapshot.items.first, line: line)
        XCTAssertEqual(row, try XCTUnwrap(OrderJSON.summary(object(serverRow))), line: line)
        let texts = OrderDraftTexts()
        let cell = try XCTUnwrap(OrderAmountCells.view(row).right, line: line)
        guard let expected else {
            XCTAssertNil(OrderListAmountText.display(cell, hidden: false), line: line)
            return
        }
        let amount = OrderListAmountText.display(cell, hidden: false) ?? "无金额"
        let status = OrderStatusLine.label(row, texts: texts, hidden: false)
        XCTAssertEqual("\(texts.text(cell.labelKey)) \(amount)，\(status)", expected, line: line)
    }

    private func object(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func detail(_ json: String) throws -> OrderDetail {
        try XCTUnwrap(OrderJSON.detail(object(json)))
    }
}

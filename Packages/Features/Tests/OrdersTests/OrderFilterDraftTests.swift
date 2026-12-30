import CouliNetwork
import OrderCore
import XCTest

/// 用户可能正在输入下一次搜索。操作筛选时保留编辑文字，按最后一次确定的搜索词加载。
@MainActor
final class OrderFilterDraftTests: XCTestCase {
    func testResetKeepsUnsubmittedInputWithoutSendingIt() async {
        let env = FakeOrderEnv()
        OrdersStub.install { _ in OrderFixtures.ok(OrderFixtures.page([OrderFixtures.row("o1")])) }
        let list = OrderListController(api: makeOrdersClient(), gate: OrderRateGate(), env: env, cache: nil)
        list.start()
        await eventually { list.snapshot.phase == .content }
        list.updateSearchText("纸巾")
        XCTAssertTrue(list.submitSearch())
        await eventually { list.snapshot.phase == .content }
        list.updateSearchText("新输入")
        XCTAssertTrue(list.setPlatform("jd"))
        await eventually { list.snapshot.phase == .content }
        XCTAssertEqual(list.snapshot.searchText, "新输入")
        XCTAssertEqual(OrdersStub.requests("/v1/orders").last?.query["q"], "纸巾")
        list.updateSearchText("等我写完")
        let count = OrdersStub.requests("/v1/orders").count
        XCTAssertTrue(list.clearFilters())
        await eventually { list.snapshot.phase == .content }
        XCTAssertEqual(list.snapshot.searchText, "等我写完")
        XCTAssertEqual(list.snapshot.query.keyword, "纸巾")
        XCTAssertEqual(OrdersStub.requests("/v1/orders").dropFirst(count).map(\.query),
                       [["scope": "self", "q": "纸巾"]])
        XCTAssertFalse(list.clearFilters(), "没有筛选项时不额外刷新")
        XCTAssertEqual(OrdersStub.requests("/v1/orders").count, count + 1)
        XCTAssertTrue(list.submitSearch())
        await eventually { list.snapshot.phase == .content }
        XCTAssertEqual(OrdersStub.requests("/v1/orders").last?.query["q"], "等我写完")
        XCTAssertTrue(list.setScope("share"))
        XCTAssertTrue(list.snapshot.searchText.isEmpty, "切换订单类型仍要清空原搜索")
        list.leave()
    }
}

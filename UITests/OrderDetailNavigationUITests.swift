import XCTest

/// 从订单 Tab 进入详情，验证系统栏、系统返回与边缘手势。全部请求仅使用本地订单场景。
@MainActor
final class OrderDetailNavigationUITests: XCTestCase, OrderVisualUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testSystemBackAndEdgeSwipeReturnToTheSameOrderCard() throws {
        let item = try detail("detail_estimated")
        let id = try XCTUnwrap(item["order_id"] as? String)
        let page: [String: Any] = ["items": [item], "next_cursor": NSNull(), "earliest_visible_date": NSNull()]
        let app = try launchOrders(list: ["self": page], details: [id: item], expect: id)
        let card = node(app, "order.card." + id)
        openDetail(app, id)
        let bar = app.navigationBars["订单详情"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "需要系统导航栏")
        XCTAssertEqual(bar.buttons.count, 1, "只保留系统返回")
        bar.buttons.firstMatch.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.isHittable)
        openDetail(app, id)
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.45))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.45))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(card.waitForExistence(timeout: 5), "右滑返回原订单页")
        XCTAssertTrue(card.isHittable)
        XCTAssertFalse(bar.exists)
        XCTAssertEqual(routes(app), Array(repeating: "route:OrderDetail?order_id=" + id, count: 2))
    }

    func testGoneOrderHasSystemBackWithoutAnotherAction() throws {
        let item = try detail("detail_estimated")
        let id = try XCTUnwrap(item["order_id"] as? String)
        let page: [String: Any] = ["items": [item], "next_cursor": NSNull(), "earliest_visible_date": NSNull()]
        let app = try launchOrders(list: ["self": page], expect: id)
        let card = node(app, "order.card." + id)
        card.tapCardBody()
        XCTAssertTrue(node(app, "orderDetail.empty").waitForExistence(timeout: 10))
        let bar = app.navigationBars["订单详情"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertFalse(node(app, "orderDetail.staleRetry").exists)
        XCTAssertFalse(node(app, "orderDetail.help").exists)
        XCTAssertFalse(node(app, "orderDetail.product").exists)
        bar.buttons.firstMatch.tap()
        // 30701 已撤销可见性。返回原列表时不能再显示这张卡或允许重新进入。
        XCTAssertTrue(node(app, "orders.empty.self").waitForExistence(timeout: 5))
        XCTAssertFalse(card.exists)
        XCTAssertFalse(bar.exists)
        XCTAssertEqual(routes(app), ["route:OrderDetail?order_id=" + id])
    }
}

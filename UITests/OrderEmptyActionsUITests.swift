import Foundation
import XCTest

/// APP-08 / L-ORD-4。真实页面、现有本机替身及只读请求日志。
/// 组合用例中，不带 q 固定返回一页订单，带 q 固定为空。是否真的保留筛选看实际请求。
@MainActor
final class OrderEmptyActionsUITests: XCTestCase, OrderVisualUITest, TradeUITest {
    private let number = "3700000000000000001"
    private let clearFilters = "orders.empty.clearFilters"
    private let clearSearch = "orders.empty.clearSearch"
    private let conditions = "orders.empty.conditions"
    private let filters = ["status", "platform", "month"]

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    func testClearFiltersKeepsOrderNumberAndRequestsOneUnfilteredFirstPage() throws {
        let app = try start()
        let defaults = labels(app)
        let selected = try applyFilters(app)
        try submitNumber(app, selected)
        try assertBothExits(app)

        let before = requests(app)
        try button(app, clearFilters).tap()
        assertOneRequest(app, after: before, query: ["q": number, "scope": "self"])
        XCTAssertTrue(node(app, clearSearch).waitForExistence(timeout: 6))
        XCTAssertFalse(node(app, clearFilters).exists)
        XCTAssertFalse(node(app, conditions).exists)
        XCTAssertEqual(app.textFields["orders.search"].value as? String, number)
        XCTAssertEqual(labels(app), defaults, "三个筛选项均恢复默认显示")

        let next = requests(app)
        try button(app, clearSearch).tap()
        assertOneRequest(app, after: next, query: ["scope": "self"])
        XCTAssertTrue(node(app, "order.card.A").waitForExistence(timeout: 6))
        XCTAssertFalse(node(app, "orders.searchEmpty").exists)
        XCTAssertFalse(node(app, "orders.search.clear").exists)
    }

    func testClearOrderNumberRetainsStatusPlatformMonthAndRefreshesOnlyOnce() throws {
        let app = try start()
        let selected = try applyFilters(app)
        let active = labels(app)
        try submitNumber(app, selected)
        try assertBothExits(app)

        let before = requests(app)
        try button(app, clearSearch).tap()
        assertOneRequest(app, after: before, query: selected)
        XCTAssertTrue(node(app, "order.card.A").waitForExistence(timeout: 6))
        XCTAssertEqual(labels(app), active)
        XCTAssertFalse(node(app, "orders.search.clear").exists)
        XCTAssertFalse(node(app, "orders.searchEmpty").exists)
        XCTAssertFalse(node(app, clearSearch).exists)
        XCTAssertFalse(node(app, clearFilters).exists)
    }

    func testFilterOnlyEmptyDoesNotSubmitOrEraseAnUnsubmittedSearchDraft() throws {
        let app = try start()
        SegmentedTab.orderScope(app, "share").tap()
        XCTAssertTrue(node(app, "orders.empty.share").waitForExistence(timeout: 8))
        assertDefaultEmpty(app)
        let initial = labels(app)
        let before = requests(app)
        XCTAssertTrue(pickStatus(app, "credited"))
        assertOneRequest(app, after: before, query: ["scope": "share", "status_group": "credited"])
        XCTAssertTrue(node(app, "orders.searchEmpty").waitForExistence(timeout: 6))
        XCTAssertTrue(node(app, conditions).waitForExistence(timeout: 5))
        XCTAssertFalse(node(app, clearSearch).exists)
        XCTAssertFalse(node(app, "orders.empty.share").exists)

        let start = requests(app)
        let field = try openSearch(app)
        field.typeText(number)
        XCTAssertEqual(field.value as? String, number)
        XCTAssertEqual(requests(app), start, "只输入，不提交")
        try button(app, clearFilters).tap()
        assertOneRequest(app, after: start, query: ["scope": "share"])
        XCTAssertTrue(node(app, "orders.empty.share").waitForExistence(timeout: 6))
        assertDefaultEmpty(app)
        XCTAssertEqual(field.value as? String, number)
        XCTAssertEqual(labels(app), initial)
    }

    func testNoOrdersAndNoConditionsKeepsDefaultEmptyStateInEachScope() {
        let app = launch(["-CouliStartTab", "orders", "-CouliFakeOrders", "empty"])
        XCTAssertTrue(node(app, "orders.empty.self").waitForExistence(timeout: 12))
        assertDefaultEmpty(app)
        SegmentedTab.orderScope(app, "share").tap()
        XCTAssertTrue(node(app, "orders.empty.share").waitForExistence(timeout: 8))
        assertDefaultEmpty(app)
    }

    private func start() throws -> XCUIApplication {
        var visible = try listPage("list_self")
        visible["next_cursor"] = NSNull()
        let empty = try listPage("list_self_empty")
        let app = try launchOrders(list: ["self": visible, "share": empty, "q:" + number: empty], expect: "A")
        try requireLog(app)
        XCTAssertEqual(requests(app), ["request:GET /v1/orders?scope=self"])
        return app
    }

    private func labels(_ app: XCUIApplication) -> [String] {
        filters.map { node(app, "orders.filter." + $0).label }
    }

    private func applyFilters(_ app: XCUIApplication) throws -> [String: String] {
        var query = ["scope": "self", "status_group": "credited"]
        let before = requests(app)
        XCTAssertTrue(pickStatus(app, "credited"))
        assertOneRequest(app, after: before, query: query)
        for key in ["platform", "month"] {
            node(app, "orders.filter." + key).tap()
            let option: XCUIElement
            if key == "platform" {
                option = node(app, "orders.option.taobao")
            } else {
                // 取当前画面提供的第一个月，不假定运行日或时区。
                let month = NSPredicate(format: "identifier MATCHES %@", #"orders\.option\.[0-9]{4}-[0-9]{2}"#)
                option = app.descendants(matching: .any).matching(month).firstMatch
            }
            XCTAssertTrue(option.waitForExistence(timeout: 6))
            let value = String(option.identifier.dropFirst("orders.option.".count))
            query[key == "month" ? "paid_month" : "platform"] = value
            let last = requests(app)
            option.tap()
            XCTAssertTrue(option.waitForNonExistence(timeout: 5))
            assertOneRequest(app, after: last, query: query)
        }
        XCTAssertTrue(node(app, "order.card.A").waitForExistence(timeout: 6))
        return query
    }

    private func openSearch(_ app: XCUIApplication) throws -> XCUIElement {
        node(app, "orders.searchToggle").tap()
        let field = app.textFields["orders.search"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        return field
    }

    private func submitNumber(_ app: XCUIApplication, _ filters: [String: String]) throws {
        let field = try openSearch(app)
        let before = requests(app)
        field.typeText(number + "\n")
        var expected = filters
        expected["q"] = number
        assertOneRequest(app, after: before, query: expected)
        XCTAssertTrue(node(app, "orders.searchEmpty").waitForExistence(timeout: 6))
        XCTAssertFalse(node(app, "orders.empty.self").exists)
    }

    private func assertBothExits(_ app: XCUIApplication) throws {
        let summary = node(app, conditions)
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        let status = try XCTUnwrap(Self.statusLabels["credited"])
        XCTAssertTrue(summary.label.contains(status))
        let platform = node(app, "orders.filter.platform").label
        XCTAssertFalse(platform.isEmpty)
        XCTAssertTrue(summary.label.contains(platform))
        XCTAssertFalse(summary.label.contains(number), "当前筛选只列筛选项")
        _ = try button(app, clearFilters)
        _ = try button(app, clearSearch)
    }

    private func assertDefaultEmpty(_ app: XCUIApplication) {
        for id in ["orders.searchEmpty", clearSearch, clearFilters, conditions] {
            XCTAssertFalse(node(app, id).exists, id)
        }
    }

    private func button(_ app: XCUIApplication, _ id: String) throws -> XCUIElement {
        let action = app.buttons.matching(identifier: id)
        XCTAssertTrue(action.firstMatch.waitForExistence(timeout: 5), id)
        XCTAssertEqual(action.count, 1, id)
        XCTAssertTrue(action.firstMatch.isEnabled, id)
        return action.firstMatch
    }

    private func assertOneRequest(
        _ app: XCUIApplication, after before: [String], query: [String: String],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let params = query.keys.sorted().map { "\($0)=\(query[$0] ?? "")" }.joined(separator: "&")
        UIWait.until("提交第一页请求", ceiling: 6, file: file, line: line) {
            requests(app).count > before.count
        }
        UIWait.until("这次请求结算", ceiling: 6, file: file, line: line) {
            !node(app, "orders.loading").exists &&
                ["order.card.A", "orders.searchEmpty", "orders.empty.share"].contains { node(app, $0).exists }
        }
        XCTAssertEqual(requests(app), before + ["request:GET /v1/orders?" + params], file: file, line: line)
    }
}

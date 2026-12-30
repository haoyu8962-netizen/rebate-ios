import Foundation
import UIKit
import XCTest

/// APP-08v 的 UI 测试入口：真实 App（Debug）+ 本机假服务（`-CouliFakeLoginServer`）+ 新 Debug 输入（§2.2，实现方在 App target 的
/// `#if DEBUG` 里接，Release 不存在；调试开关只走启动参数 / 环境变量，不写 App 标准偏好）：
///
/// 环境变量 `COULI_FAKE_ORDER_VISUAL` = UTF-8 JSON 对象的 Base64：
/// `{"list": {"self": <OrderListData>, "share": <OrderListData>, "q:<词>": <OrderListData>, "cursor:<游标>":
/// <OrderListData>},
///   "details": {"<order_id>": <OrderDetail>}}`（报文原样来自 specs/order-vectors.json 的 visualOrders）。生效时假服务：
/// - `GET /v1/orders`：有 cursor 回 `cursor:<游标>`、有 q 回 `q:<词>`、否则按 scope 回 `self` / `share`；缺省回空页；
/// - `GET /v1/orders/<order_id>`：回 `details` 里同 id 的报文；没有回 30701；`GET /v1/orders/pending-tracks` 回空；
/// - 只读记录 `debug.order.log`（根视图左上 1 × 1 只读元素，accessibilityValue = 全部记录按发生顺序以「 | 」连接）：
///   `request:<方法> <路径>[?<查询串按键名排序 k=v&…>]`（假服务收到的每个订单请求，不含待跟单卡）；
///   `route:<路由名>[?<参数按键名排序 k=v&…，嵌套对象按点号展开，如 context.order_id=C>]`（订单列表 / 详情经 App 出口打开的每个路由）；
///   `cs:OrderDetail`（【联系客服】交给统一客服出口一次）；`copy:<原文>`（订单号经剪贴板统一写入口写入一次）。
@MainActor
protocol OrderVisualUITest: XCTestCase {}

enum OrderVisualUIError: Error, CustomStringConvertible {
    case notInjected(String)

    var description: String {
        switch self {
        case let .notInjected(what):
            "假服务没有按 COULI_FAKE_ORDER_VISUAL 回答注入的数据（\(what)；§2.2 Debug 输入未接）"
        }
    }
}

extension OrderVisualUITest {
    static func repo() -> URL {
        var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: directory.appendingPathComponent("contract.lock").path) {
            directory = directory.deletingLastPathComponent()
        }
        return directory
    }

    func visual() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.repo().appendingPathComponent("specs/order-vectors.json"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(root["visualOrders"] as? [String: Any])
    }

    func listPage(_ name: String) throws -> [String: Any] {
        if let page = try (visual()["pages"] as? [String: Any])?[name] as? [String: Any] {
            return page
        }
        // v3：iOS 独立组 specs/order-visual-extra-pages.json
        let data = try Data(contentsOf: Self.repo().appendingPathComponent("specs/order-visual-extra-pages.json"))
        let extra = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap((extra["pages"] as? [String: Any])?[name] as? [String: Any], "缺 pages.\(name)")
    }

    func detail(_ name: String) throws -> [String: Any] {
        let root = try visual()
        if let found = (root["details"] as? [String: Any])?[name] as? [String: Any] {
            return found
        }
        return try XCTUnwrap((root["reasonDetails"] as? [String: Any])?[name] as? [String: Any], "缺 \(name)")
    }

    /// 启动并直接进订单 Tab；`expect` 是注入数据里应出现的第一张卡（不是 DebugFakeOrders 通用样例），没出现即抛错结束。
    func launchOrders(list: [String: Any], details: [String: Any] = [:], expect: String,
                      extra: [String] = []) throws -> XCUIApplication {
        let app = XCUIApplication()
        let payload: [String: Any] = ["list": list, "details": details]
        app.launchEnvironment["COULI_FAKE_ORDER_VISUAL"] = try JSONSerialization.data(withJSONObject: payload)
            .base64EncodedString()
        app.launchArguments += [
            "-CouliPrivacyPreset", "consented", "-CouliFakeLoginServer", "-CouliUpdateReset", "1",
            "-CouliHideDebugInfo", "1", "-CouliFakeTradeLoggedIn", "-CouliFakeTradeNoExternal",
            "-CouliStartTab", "orders",
        ] + extra
        app.launch()
        XCTAssertTrue(ShellTabBar.bar(app).waitForExistence(timeout: 30), "没有进入 Tab 外壳")
        guard node(app, "order.card.\(expect)").waitForExistence(timeout: 15) else {
            throw OrderVisualUIError.notInjected("订单卡 \(expect)")
        }
        return app
    }

    /// 进某张卡的详情（真点卡上的文字）。
    func openDetail(_ app: XCUIApplication, _ id: String) {
        node(app, "order.card.\(id)").tapCardBody()
        XCTAssertTrue(node(app, "orderDetail.product").waitForExistence(timeout: 10), "没有进 \(id) 详情")
    }

    func node(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// `debug.order.log` 的全部记录（没有该元素时为空数组，由调用方断言报红）。
    func log(_ app: XCUIApplication) -> [String] {
        let element = node(app, "debug.order.log")
        guard element.exists, let value = element.value as? String, !value.isEmpty else { return [] }
        return value.components(separatedBy: " | ")
    }

    func requireLog(_ app: XCUIApplication, file _: StaticString = #filePath, line _: UInt = #line) throws {
        guard node(app, "debug.order.log").waitForExistence(timeout: 5) else {
            throw OrderVisualUIError.notInjected("只读记录 debug.order.log")
        }
    }

    func routes(_ app: XCUIApplication) -> [String] {
        log(app).filter { $0.hasPrefix("route:") || $0.hasPrefix("cs:") }
    }

    func requests(_ app: XCUIApplication) -> [String] {
        log(app).filter { $0.hasPrefix("request:") }
    }

    /// 等记录条数变化（真点之后）。
    func waitLog(_ app: XCUIApplication, beyond count: Int, timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, log(app).count <= count {
            Thread.sleep(forTimeInterval: 0.2)
        }
        Thread.sleep(forTimeInterval: 0.3)
    }

    /// 在元素命中区（读屏框即按钮框）内某个相对位置真点（dx / dy 为 0…1）；默认中点。
    func tap(_ element: XCUIElement, dx: CGFloat = 0.5, dy: CGFloat = 0.5) {
        element.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)).tap()
    }

    /// 命中区边缘内 1pt 处真点（上 / 下 / 左 / 右）。
    func tapEdge(_ element: XCUIElement, _ edge: UIRectEdge) {
        let frame = element.frame
        let dx: CGFloat = switch edge {
        case .left: 1 / frame.width
        case .right: 1 - 1 / frame.width
        default: 0.5
        }
        let dy: CGFloat = switch edge {
        case .top: 1 / frame.height
        case .bottom: 1 - 1 / frame.height
        default: 0.5
        }
        tap(element, dx: dx, dy: dy)
    }

    /// 无障碍树深度优先顺序（有名称的元素）。顺序是读屏遍历的近似，实机 VoiceOver 仍须人工核对。
    func readingOrder(_ app: XCUIApplication) throws -> [ProductVisualA11yItem] {
        var items: [ProductVisualA11yItem] = []
        func walk(_ element: XCUIElementSnapshot) {
            if !element.label.isEmpty {
                items.append(ProductVisualA11yItem(type: element.elementType, id: element.identifier,
                                                   label: element.label, frame: element.frame))
            }
            element.children.forEach(walk)
        }
        try walk(app.snapshot())
        return items
    }

    func keep(_ items: [ProductVisualA11yItem], _ name: String) {
        let text = items.enumerated()
            .map { "\($0.offset)\t\($0.element.type.rawValue)\t\($0.element.id)\t\($0.element.label)" }
        let attachment = XCTAttachment(string: text.joined(separator: "\n"))
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// 读屏顺序里第一个满足条件的位置。
    func index(_ items: [ProductVisualA11yItem], _ what: String, file: StaticString = #filePath, line: UInt = #line,
               where predicate: (ProductVisualA11yItem) -> Bool) -> Int {
        guard let found = items.firstIndex(where: predicate) else {
            XCTFail("读屏树里没有 \(what)", file: file, line: line)
            return Int.max
        }
        return found
    }

    func occurrences(_ text: String, in label: String) -> Int {
        label.components(separatedBy: text).count - 1
    }
}

// MARK: - 第 4 批新稿的入口（状态系统下拉、长按复制、右上搜索）

extension OrderVisualUITest {
    /// 状态分组选项的显示名（契约 order_status_group.*）：系统菜单项按名称找（Picker 里的标识不一定透到菜单项）。
    static var statusLabels: [String: String] {
        ["all": "全部", "estimating": "预估中", "credited": "已结算", "no_rebate": "无返利"]
    }

    /// 打开状态下拉（系统菜单）里的一项：先找标识 orders.group.<group>，再按名称找菜单按钮。
    func statusOption(_ app: XCUIApplication, _ group: String) -> XCUIElement {
        let byID = node(app, "orders.group.\(group)")
        if byID.exists {
            return byID
        }
        return app.buttons[Self.statusLabels[group] ?? group].firstMatch
    }

    /// 真点状态下拉并选一项（系统菜单）；返回选项是否出现过。
    @discardableResult
    func pickStatus(_ app: XCUIApplication, _ group: String) -> Bool {
        node(app, "orders.filter.status").tap()
        let option = statusOption(app, group)
        guard option.waitForExistence(timeout: 5) else { return false }
        option.tap()
        return true
    }

    /// 长按菜单里的「复制订单号 …」（菜单项标识可能不透出，按名称前缀兜底）。
    func copyMenuItem(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'order.copy' OR label BEGINSWITH '复制订单号'")).firstMatch
    }

    /// 键盘是否弹出。
    func keyboardShown(_ app: XCUIApplication) -> Bool {
        app.keyboards.firstMatch.exists
    }
}

/// 平台带图标的 Label 和月份的 Text 会由系统转成菜单操作。前者在部分系统下不保留 Picker 的 id。
/// 整个菜单可能位于独立窗口，按 App 的读屏树找按钮，不在订单列表或第一个窗口里找。
@MainActor
enum OrderFilterMenu: String {
    case platform
    case month

    /// 应用自绘控件 ≥ 44 pt（01 §7.5，半点取整余量）。系统菜单行高由 iOS 定（26.5 实测 42），下限取 Apple HIG 最小 28 pt。
    private static let appTarget: CGFloat = 43.5
    private static let systemRowFloor: CGFloat = 28
    private typealias AllRow = (row: XCUIElement, height: CGFloat)

    var allTitle: String {
        self == .month ? "全部月份" : "全部平台"
    }

    func trigger(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["orders.filter.\(rawValue)"].firstMatch
    }

    /// 只认系统操作行。文字必须与读屏名完全一致，排除底下的同名筛选按钮。
    func option(_ app: XCUIApplication, id: String, title: String) -> XCUIElement {
        let predicate = NSPredicate(
            format: "identifier == %@ OR (label == %@ AND NOT (identifier BEGINSWITH 'orders.filter.'))",
            "orders.option." + id, title
        )
        let button = app.buttons.matching(predicate).firstMatch
        if button.exists {
            return button
        }
        return app.menuItems.matching(predicate).firstMatch
    }

    /// 系统弹出菜单相对触发按钮定位，不能拿屏幕高度的固定比例作拖动起点。
    /// 保留真实滚动区域，避免读屏树里可见、但被菜单视口裁掉的选项提前通过。
    struct Row {
        let id: String
        let title: String
        let frame: CGRect
        let viewport: CGRect

        var fullyVisible: Bool {
            !frame.isEmpty && viewport.insetBy(dx: -0.5, dy: -0.5).contains(frame)
        }
    }

    func rows(_ app: XCUIApplication) throws -> [Row] {
        var items: [Row] = []
        func visit(_ node: XCUIElementSnapshot, visible: CGRect) {
            var viewport = visible
            switch node.elementType {
            case .menu, .scrollView, .collectionView, .table, .window:
                if !node.frame.isEmpty {
                    viewport = visible.intersection(node.frame)
                }
            case .button, .menuItem:
                let prefix = "orders.option."
                if node.identifier.hasPrefix(prefix) {
                    let id = String(node.identifier.dropFirst(prefix.count))
                    items.append(Row(id: id, title: node.label, frame: node.frame, viewport: viewport))
                } else if self == .platform, !node.identifier.hasPrefix("orders.filter."),
                          let id = ["淘宝": "taobao", "京东": "jd", "拼多多": "pdd"][node.label] {
                    items.append(Row(id: id, title: node.label, frame: node.frame, viewport: viewport))
                }
            default:
                break
            }
            for child in node.children {
                visit(child, visible: viewport)
            }
        }
        try visit(app.snapshot(), visible: app.frame)
        return items.sorted { $0.frame.midY < $1.frame.midY }
    }

    private func drag(_ app: XCUIApplication, rows: [Row]) throws {
        let visible = rows.filter(\.fullyVisible)
        func center(_ row: Row) -> XCUICoordinate? {
            let item = option(app, id: row.id, title: row.title)
            guard item.exists, item.isHittable else { return nil }
            return item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        }
        let from = try XCTUnwrap(visible.reversed().lazy.compactMap(center).first, "菜单内没有可触摸的滚动起点")
        let to = try XCTUnwrap(visible.lazy.compactMap(center).first, "菜单内没有可触摸的滚动终点")
        XCTAssertGreaterThan(from.screenPoint.y, to.screenPoint.y, "拖动须落在两个不同的菜单项上")
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: XCUIGestureVelocity(350),
                   thenHoldForDuration: 0.15)
    }

    func select(_ app: XCUIApplication, id: String, title: String, mustScroll: Bool = false) throws {
        let marker = app.descendants(matching: .any)["orders.option.all"].firstMatch
        guard marker.waitForExistence(timeout: 5) else {
            XCTFail("未打开\(allTitle)菜单")
            return
        }
        XCTAssertEqual(marker.label, allTitle, "打开的是正确的系统菜单")
        XCTAssertFalse(app.buttons["关闭"].firstMatch.exists, "自绘半屏有【关闭】且选项标识相同，不能按系统行验收")
        let all = (row: marker, height: marker.frame.height) // 滚动后「全部」可能移出读屏树，先记行高
        XCTAssertGreaterThanOrEqual(all.height, Self.systemRowFloor, "「\(allTitle)」行高不低于系统控件下限")
        if self == .month {
            try selectMonth(app, id: id, title: title, all: all, mustScroll: mustScroll)
            return
        }
        var current = try rows(app)
        func ready() -> XCUIElement? {
            guard current.contains(where: { $0.id == id && $0.fullyVisible }) else { return nil }
            let target = option(app, id: id, title: title)
            return target.exists && target.isHittable ? target : nil
        }
        if mustScroll {
            XCTAssertNil(ready(), "前提：末项起初无法完整命中")
        }
        var moved = false
        for _ in 0..<10 {
            if ready() != nil {
                break
            }
            let before = current
            try drag(app, rows: before)
            current = try rows(app)
            let changed = before.contains { old in
                current.contains { $0.id == old.id && $0.frame.midY < old.frame.midY - 1 }
            }
            let newlyVisible = current.contains { item in
                item.fullyVisible && !before.contains { $0.id == item.id && $0.fullyVisible }
            }
            guard changed || newlyVisible else {
                XCTFail("菜单未向后滚动或已意外关闭，目标 \(title)，可见项 \(current.filter(\.fullyVisible).map(\.title))")
                return
            }
            moved = true
        }
        guard let target = ready() else {
            XCTFail("菜单中没有完整可点击的 \(title)，现有项 \(current.map(\.title))")
            return
        }
        XCTAssertTrue(!mustScroll || moved, "长菜单须由真实手势滚到末项")
        tapAndVerify(app, target: target, title: title, all: all)
    }

    /// 长菜单的末月可能尚未进入系统读屏树。先滚动到完整可点，再由原入口核对尺寸、读屏和选中状态。
    private func selectMonth(_ app: XCUIApplication, id: String, title: String, all: AllRow, mustScroll: Bool) throws {
        let target = try visibleMonth(app, id: id, title: title, mustScroll: mustScroll)
        guard target.exists, target.isEnabled, target.isHittable else {
            XCTFail("\(title) 不是可用的月份操作")
            return
        }
        tapAndVerify(app, target: target, title: title, all: all)
    }

    private func tapAndVerify(_ app: XCUIApplication, target: XCUIElement, title: String, all: AllRow) {
        XCTAssertEqual(target.label, title, "菜单项的读屏名正确且不含多余图标描述")
        XCTAssertGreaterThanOrEqual(target.frame.height, Self.systemRowFloor, "系统菜单行高不低于系统控件下限")
        XCTAssertGreaterThanOrEqual(target.frame.height, all.height - 0.5, "\(title) 不矮于同一菜单的「\(allTitle)」行")
        XCTAssertGreaterThanOrEqual(target.frame.width, Self.appTarget, "菜单项命中宽度 ≥ 44 pt")
        if self == .month {
            target.tap()
        } else {
            target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(target.waitForNonExistence(timeout: 5), "选中后菜单操作行消失")
        XCTAssertFalse(all.row.exists, "选中后系统菜单关闭")
        let button = trigger(app)
        guard button.waitForExistence(timeout: 5) else {
            XCTFail("选中后找不到筛选入口 \(rawValue)")
            return
        }
        XCTAssertGreaterThanOrEqual(min(button.frame.width, button.frame.height), Self.appTarget, "自绘筛选入口 ≥ 44 pt")
        XCTAssertEqual(button.label, title, "筛选按钮读出选中的完整值")
        XCTAssertEqual(button.value as? String, "已收起", "菜单关闭后的读屏状态")
    }
}

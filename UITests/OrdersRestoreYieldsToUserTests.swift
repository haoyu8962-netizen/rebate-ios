import XCTest

/// FU-IOS-NATIVE-TABBAR 测试 v6（评审 r1 S1-1；编排 11-10 08:44，notices 第 12097 行）：订单恢复到原位后，用户马上用真实手势
/// 回到顶部（真拖 / 点状态栏），列表能到顶并停住，不被拉回原位；Tab 切回订单（非冷启动）同样如此。
/// 「恢复后被系统重置回顶 → 补对齐到目标」由 OrdersProcessRestoreTests.testColdStartOpensOrdersTabRestoredToAnchor 守（保留不动）。
///
/// 证据边界（iOS #16 验收 2026-12-22）：冷启动的两条不能证明「补对齐」（`OrdersScreen.settleRestore`，对齐后 2 秒内只补一次）会让位给用户。
/// iOS 26.5 实测系统约在对齐后 1 秒就把列表重置回顶、用掉这一次补对齐，而 XCTest 看到锚点时已过了约 2.2 秒，手势总在窗口之后。
/// 让位（m13 / m14）只由进程内用例 AppTests/OrdersRestoreSettleSequenceTests 直接驱动位置序列证明；本文件是真实手势的端到端补充。
///
/// 用时上限：只有点状态栏那条有——看到锚点后 1.8 秒内到顶，超出就失败；这不代表落在补对齐窗口里。
/// 两条真拖没有用时上限：XCUI 发出手势前还要等空闲、查元素，切回 Tab 那条实测从看到锚点到发出手势约 3 秒。
@MainActor
final class OrdersRestoreYieldsToUserTests: XCTestCase, TradeUITest {
    private let first = "order.card.ord-3741234567890123456"
    private let arguments = ["-CouliStartTab", "orders", "-CouliFakeOrdersKeepState"]

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    /// 1. 冷启动恢复到锚点后立即真拖回顶部（v7：一次快甩到不了顶，实现 r5 实测）：第一次甩动后 2.5 秒内锚点没有被拉回视口顶部；
    /// 再甩到顶为止（总共最多 3 次），到顶后仍在顶部。
    func testColdRestoreThenDragToTopIsNotPulledBack() {
        let (app, anchor) = coldRestored()
        flingUntilTopAndHold(app, anchor: anchor, how: "真拖")
    }

    /// 2. 冷启动恢复到锚点后立即点状态栏：看到锚点后 1.8 秒内回到顶部，之后 2.5 秒停在顶部、不回弹。不证明补对齐让位（见文件头）。
    /// XCUI 点不到系统状态栏这个元素（它属于 SpringBoard）；按坐标点窗口顶边状态栏区域，与用户点状态栏同一条系统回顶路径
    /// （UIScrollView scrollsToTop）。若这一下根本没回顶，判「回顶方式在本机不生效」并失败，不当作通过。
    func testColdRestoreThenStatusBarTapToTopIsNotPulledBack() throws {
        let (app, anchor) = coldRestored(reportTop: true)
        let seen = Date()
        let top = DarwinSignal(UITestSignalNames.ordersAtTop)
        // 点状态栏左侧。iOS 18.1 的 iPhone 16 模拟器上，点顶部中央不会触发回顶。
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0)).withOffset(CGVector(dx: 0, dy: 12)).tap()
        try assertStaysAtTop(app, since: seen, signal: top, anchor: anchor, how: "点状态栏回顶")
    }

    // #24 test-change：下钻详情后，真机手势从左缘滑回。顶部订单和原来一样，不能掉回第一张。
    func testDetailEdgeSwipePreservesOrderAtTopOfViewport() {
        let app = launch(["-CouliStartTab", "orders"])
        XCTAssertTrue(element(app, first).waitForExistence(timeout: 30))
        let anchor = scrollAway(app)
        let viewport = element(app, "orders.list").frame.intersection(app.frame)
        let visible = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'order.card.ord-'")).allElementsBoundByIndex
        guard let card = visible.first(where: { viewport.contains($0.frame) && $0.isHittable }) else {
            return XCTFail("没有可进入详情的完整订单卡")
        }
        card.tapCardBody()
        let bar = app.navigationBars["订单详情"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "orderDetail.product").waitForExistence(timeout: 10))
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.003, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
        edge.press(forDuration: 0.08, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(bar.waitForNonExistence(timeout: 6), "系统边缘右滑应退出订单详情")
        XCTAssertTrue(element(app, "orders.list").waitForExistence(timeout: 8))
        UIWait.until("原列表锚点恢复", ceiling: 8) { self.topCard(app) == anchor }
        XCTAssertFalse(element(app, first).isHittable)
        XCTAssertTrue(element(app, card.identifier).isHittable)
    }

    /// 3. Tab 切回订单（非冷启动，列表重建后做一次性顶对齐）后立即真拖回顶部：2 秒后仍在顶部。
    func testTabSwitchBackThenDragToTopIsNotPulledBack() {
        let app = launch(["-CouliStartTab", "orders"])
        XCTAssertTrue(element(app, first).waitForExistence(timeout: 30), "订单列表出现")
        let anchor = scrollAway(app)
        ShellTabBar.tap(app, "首页")
        XCTAssertTrue(element(app, "orders.list").waitForNonExistence(timeout: 10), "已切到首页")
        ShellTabBar.tap(app, "订单")
        XCTAssertTrue(element(app, "orders.list").waitForExistence(timeout: 10), "切回订单 Tab")
        // v7：切回后列表保持原位、不做顶对齐（实现 r5 实测），「已回原位」与 OrdersShotTests.testTabSwitchKeepsTopOrder 同口径：顶部那张卡 == 锚点
        UIWait.until("切回后顶部订单仍是原来那张（\(anchor)）", ceiling: 10) { topCard(app) == anchor }
        XCTAssertEqual(topCard(app), anchor, "前提不成立：切回后顶部订单不是原来那张")
        flingUntilTopAndHold(app, anchor: anchor, how: "切回 Tab 后真拖")
    }

    // MARK: - 工具

    /// 滚下去、记下顶部订单 → 进后台（等保存完成信号）→ 结束进程 → 冷启动直接进订单 Tab，等它恢复到锚点。
    private func coldRestored(reportTop: Bool = false) -> (XCUIApplication, String) {
        let app = launch(arguments)
        XCTAssertTrue(element(app, first).waitForExistence(timeout: 30), "订单列表出现")
        let anchor = scrollAway(app)
        UIWait.pressHomeAndWaitForBackgroundSave(app)
        app.terminate()
        let restored = launch(arguments + (reportTop ? ["-CouliUITestOrdersTop"] : []))
        XCTAssertTrue(element(restored, "orders.list").waitForExistence(timeout: 30), "冷启动直接进订单 Tab")
        waitAligned(restored, to: anchor, "冷启动后恢复到锚点")
        return (restored, anchor)
    }

    /// 上滑两次离开顶部，等滚动停下，返回视口顶部那张订单。
    private func scrollAway(_ app: XCUIApplication) -> String {
        app.swipeUp()
        app.swipeUp()
        UIWait.until("列表滚下去") { !element(app, first).isHittable }
        var before: String?
        UIWait.until("滚动停下") {
            let now = topCard(app)
            defer { before = now }
            return now != nil && now == before
        }
        let anchor = before ?? ""
        XCTAssertFalse(anchor.isEmpty)
        XCTAssertNotEqual(anchor, first, "前提：已滚离顶部")
        return anchor
    }

    /// 等锚点那张卡的顶边到列表顶边附近（只查一张卡，查询快，看到即动手）。
    private func waitAligned(_ app: XCUIApplication, to anchor: String, _ what: String) {
        let card = element(app, anchor)
        let list = element(app, "orders.list")
        UIWait.until("\(what)（\(anchor)）", ceiling: 30) {
            card.exists && abs(card.frame.minY - list.frame.minY) < 40
        }
    }

    /// 一次快速向下甩动（真拖，带惯性往顶部走）。
    private func flingToTop(_ app: XCUIApplication) {
        element(app, "orders.list").swipeDown(velocity: .fast)
    }

    /// 首张订单在视口顶部。
    private func atTop(_ app: XCUIApplication) -> Bool {
        let card = element(app, first)
        return card.exists && card.isHittable && card.frame.minY >= element(app, "orders.list").frame.minY - 1
    }

    /// v7：先甩动一次，之后 2.5 秒每 0.25 秒取样，锚点卡不回到视口
    /// 顶部（不被拉回）。再甩到顶为止（总共最多 3 次；3 次仍不到顶判前提不成立），到顶后 1.5 秒内一直在顶部。
    private func flingUntilTopAndHold(_ app: XCUIApplication, anchor: String, how: String) {
        // XCUI 的一次甩动连同前后等空闲约 2.8 秒（v7 实测），甩完必然在补对齐窗口外
        flingToTop(app)
        let card = element(app, anchor)
        let list = element(app, "orders.list")
        var samples: [String] = []
        let deadline = Date().addingTimeInterval(2.5)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            let back = card.exists && abs(card.frame.minY - list.frame.minY) < 40
            samples.append(back ? "锚点在顶" : "离开")
            XCTAssertFalse(back, "\(how)第一次甩动后被拉回锚点（\(anchor)）；取样 \(samples)")
        }
        var flings = 1
        while !atTop(app), flings < 3 {
            flingToTop(app)
            flings += 1
            // 等惯性停下（只是间隔，不作判据；到没到顶由下面判）
            RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        }
        XCTAssertTrue(atTop(app), "前提不成立：\(how)甩了 \(flings) 次仍没到顶")
        let hold = Date().addingTimeInterval(1.5)
        samples = []
        while Date() < hold {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            let top = atTop(app)
            samples.append(top ? "顶" : "离顶")
            XCTAssertTrue(top, "\(how)到顶后被拉回：取样 \(samples)")
        }
    }

    /// 看到锚点后 1.8 秒内到顶（首张订单在视口顶部）；之后观察 2.5 秒，首张订单一直在顶部、锚点卡没被拉回顶部。
    private func assertStaysAtTop(
        _ app: XCUIApplication, since seen: Date, signal: DarwinSignal, anchor: String, how: String
    ) throws {
        let card = element(app, first)
        let list = element(app, "orders.list")
        let atTop = { card.exists && card.isHittable && card.frame.minY >= list.frame.minY - 1 }
        let visible = UIWait.until("\(how)后确认到顶且首张订单在视口顶部", ceiling: 5) {
            if #available(iOS 18, *), signal.lastReceivedAt == nil {
                return false
            }
            return atTop()
        }
        XCTAssertTrue(visible, "\(how)没有回到顶部：回顶方式在本机不生效或没拖到顶")
        // XCTest 还要等动画结束和多次跨进程读取。iOS 18 起用收到几何变化通知的时间作为到顶用时上界，
        // 早期系统没有 onScrollGeometryChange，仍按界面检查完成时计时。
        // 取界面确认到顶时的最近一次：加载慢时，系统重置回顶也可能在订阅后发来通知，取第一次会把用时算短。
        let reached: Date = if #available(iOS 18, *) {
            try XCTUnwrap(signal.lastReceivedAt, "未收到订单列表从离顶到回顶的信号")
        } else {
            Date()
        }
        let elapsed = reached.timeIntervalSince(seen)
        XCTAssertLessThanOrEqual(elapsed, 1.8,
                                 "\(how)：看到锚点到回顶用了 \(elapsed) 秒，超过 1.8 秒")
        let deadline = Date().addingTimeInterval(2.5)
        var samples: [String] = []
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            let top = atTop()
            samples.append(top ? "顶" : "离顶")
            XCTAssertTrue(top, "\(how)回到顶部后被拉回原目标（\(anchor)）；取样 \(samples)")
        }
    }

    /// 视口里最上面那张订单卡（底边在列表顶边以下的第一张）。
    private func topCard(_ app: XCUIApplication) -> String? {
        let listTop = element(app, "orders.list").frame.minY
        let cards = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'order.card.ord-'")).allElementsBoundByIndex
        return cards.filter { $0.frame.maxY > listTop + 1 && !$0.frame.isEmpty }
            .min { $0.frame.minY < $1.frame.minY }?.identifier
    }
}

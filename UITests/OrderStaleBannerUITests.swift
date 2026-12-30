import XCTest

/// APP-08。先在线落下首屏缓存，随后同一假用户断网冷启动。
/// DebugOrderVisual 会优先于 offline 回答，断网步骤沿用 OrderListVisualReviewR2UITests 的本机假服务。
@MainActor
final class OrderStaleBannerUITests: XCTestCase, TradeUITest {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        resetFakeSession()
    }

    func testOfflineColdStartCanRetryBesideStaleNoticeWithoutScrollingAndKeepsCachedOrder() {
        let arguments = ["-CouliStartTab", "orders", "-CouliFakeOrders"]
        let number = "3741234567890123456"
        let first = "order.card.ord-" + number
        let online = launch(arguments + ["history=2025-09-01"])
        let onlineOrder = element(online, first)
        XCTAssertTrue(onlineOrder.waitForExistence(timeout: 15))
        let original = summary(in: onlineOrder, number: number)
        XCTAssertFalse(element(online, "orders.stale").exists)
        XCTAssertFalse(element(online, "orders.stale.retry").exists)
        online.terminate()

        let app = launch(arguments + ["offline,history=2025-09-01"])
        let notice = element(app, "orders.stale")
        let order = element(app, first)
        XCTAssertTrue(notice.waitForExistence(timeout: 15))
        XCTAssertTrue(order.waitForExistence(timeout: 8))
        let before = summary(in: order, number: number)
        XCTAssertEqual(before, original, "断网冷启保留了同一笔订单的可读内容")
        let retry = app.buttons.matching(identifier: "orders.stale.retry")
        XCTAssertTrue(retry.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(retry.count, 1)
        let button = retry.firstMatch
        XCTAssertTrue(button.isEnabled && button.isHittable, "首屏无需滚动")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(button.frame))
        XCTAssertGreaterThan(button.frame.midX, notice.frame.midX)
        XCTAssertGreaterThanOrEqual(button.frame.midY, notice.frame.minY)
        XCTAssertLessThanOrEqual(button.frame.midY, notice.frame.maxY)
        XCTAssertLessThan(button.frame.maxY, element(app, "orders.filter.status").frame.minY)
        XCTAssertFalse(element(app, "orders.pageRetry").isHittable, "长列表页尾当前不可点击")

        button.tap()
        UIWait.until("仍断网，首屏提示与原来的缓存订单保留，可再次重试", ceiling: 10) {
            let item = order.descendants(matching: .any)["order.number"].firstMatch
            return notice.exists && order.exists && item.exists && item.label == before &&
                button.exists && button.isEnabled && button.isHittable
        }
        XCTAssertEqual(summary(in: order, number: number), before, "重试后仍是同一笔缓存订单")
        XCTAssertFalse(element(app, "orders.error").exists)
        XCTAssertFalse(element(app, "orders.empty.self").exists)
    }

    // order.card 只负责分组。只取这张自购卡内的整卡读屏项，不从列表中任选一行。
    private func summary(in order: XCUIElement, number: String) -> String {
        let items = order.descendants(matching: .any).matching(identifier: "order.number")
        XCTAssertTrue(items.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(items.count, 1)
        let label = items.firstMatch.label
        XCTAssertFalse(label.isEmpty)
        XCTAssertTrue(label.contains(number), "整卡摘要应属于这笔自购订单")
        return label
    }
}

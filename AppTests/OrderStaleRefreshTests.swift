@testable import Couli
import Foundation
import OrderCore
import Orders
import XCTest

/// 对应 OrderStaleBannerUITests 的执行层。真实 AppOrders、默认第一页缓存和订单请求，只替换本机响应。
@MainActor
final class OrderStaleRefreshTests: OrderVisualTestCase {
    func testStaleRetryKeepsOriginalRowsAndTimestampUntilFreshFirstPageReplacesThemOnce() async throws {
        let page = try fresh(listScript())
        try await page.prepareStale()
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        _ = await page.stable { host, _ in
            controller.snapshot.phase == .stale && host.probes["orders.stale"] != nil
        }
        let cached = controller.snapshot
        let timestamp = try XCTUnwrap(cached.staleAt)
        XCTAssertEqual(timestamp, try OrderVisualData.staleAtMillis())
        XCTAssertEqual(cached.items.first?.orderId, "A")
        XCTAssertGreaterThan(cached.items.count, 1)
        XCTAssertNil(cached.nextCursor)
        XCTAssertFalse(controller.loadMore())

        // 在主线程同步检查请求开始时的状态，响应只能在下一次让出执行权后结算。
        let before = OrderVisualStub.orderRequests
        let latest = try OrderVisualData.page("list_self")
        let replacement = try XCTUnwrap(OrderVisualData.items(latest).first { $0["order_id"] as? String == "C" })
        let one = OrderVisualData.change(latest, ["items": [replacement], "next_cursor": NSNull()])
        OrderVisualStub.update {
            $0.offline = false
            $0.pages["self"] = .data(one)
        }
        XCTAssertTrue(controller.retryPage())
        XCTAssertEqual(controller.snapshot.query.round, cached.query.round + 1)
        XCTAssertTrue(controller.snapshot.refreshing)
        XCTAssertEqual(controller.snapshot.phase, .stale)
        XCTAssertEqual(controller.snapshot.staleAt, timestamp)
        XCTAssertEqual(controller.snapshot.items, cached.items)
        XCTAssertFalse(controller.loadMore())
        _ = await page.stable { host, _ in
            controller.snapshot.phase == .content && !controller.snapshot.refreshing &&
                host.probes["orders.stale"] == nil && host.probes["order.card.C"] != nil
        }
        XCTAssertEqual(controller.snapshot.items.map(\.orderId), ["C"])
        XCTAssertNil(controller.snapshot.staleAt)
        XCTAssertNil(controller.snapshot.nextCursor)
        XCTAssertEqual(controller.snapshot.query.round, cached.query.round + 1)
        XCTAssertEqual(OrderVisualStub.orderRequests, before + [
            .init(method: "GET", path: "/v1/orders", query: ["scope": "self"]),
        ])
    }

    func testFailedStaleRetryRetainsCacheAndCanRetryAgainWithoutPaging() async throws {
        let page = try fresh(listScript())
        try await page.prepareStale()
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        _ = await page.stable { host, _ in
            controller.snapshot.phase == .stale && host.probes["orders.stale"] != nil
        }
        let cached = controller.snapshot
        XCTAssertFalse(cached.items.isEmpty)
        XCTAssertNotNil(cached.staleAt)
        let before = OrderVisualStub.orderRequests.count
        XCTAssertTrue(controller.retryPage())
        XCTAssertTrue(controller.snapshot.refreshing)
        XCTAssertEqual(controller.snapshot.items, cached.items)
        _ = await page.stable { host, _ in
            !controller.snapshot.refreshing && host.probes["orders.stale"] != nil
        }
        let attempts = OrderVisualStub.orderRequests.dropFirst(before)
        XCTAssertFalse(attempts.isEmpty)
        XCTAssertTrue(attempts.allSatisfy { $0.line == "GET /v1/orders?scope=self" })
        XCTAssertEqual(controller.snapshot.query.round, cached.query.round + 1)
        XCTAssertEqual(controller.snapshot.phase, .stale)
        XCTAssertEqual(controller.snapshot.items, cached.items)
        XCTAssertEqual(controller.snapshot.staleAt, cached.staleAt)
        XCTAssertFalse(controller.loadMore())

        let previous = OrderVisualStub.orderRequests
        OrderVisualStub.update {
            $0.offline = false
            $0.pages["self"] = .data(OrderVisualStub.emptyPage)
        }
        XCTAssertTrue(controller.retryPage())
        XCTAssertEqual(controller.snapshot.items, cached.items)
        _ = await page.stable { host, _ in
            controller.snapshot.phase == .empty && host.probes["orders.stale"] == nil
        }
        XCTAssertTrue(controller.snapshot.items.isEmpty)
        XCTAssertNil(controller.snapshot.staleAt)
        XCTAssertEqual(controller.snapshot.query.round, cached.query.round + 2)
        XCTAssertEqual(OrderVisualStub.orderRequests, previous + [
            .init(method: "GET", path: "/v1/orders", query: ["scope": "self"]),
        ])
    }
}

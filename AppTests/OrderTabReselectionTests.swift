@testable import Couli
import DesignSystem
import OrderCore
import Orders
import Router
import SwiftUI
import UIKit
import XCTest

/// 重选发生时列表已经在顶部，恢复的延迟回调还没有执行。单靠滚动位置变化无法取消这个回调。
@MainActor
final class OrderTabReselectionTests: OrderVisualTestCase {
    @MainActor
    private final class Selection: ObservableObject {
        @Published var count = 0
    }

    private struct Screen: View {
        @ObservedObject var selection: Selection
        let page: OrderListPageConfig

        var body: some View {
            OrdersScreen(config: page)
                .environment(\.couliTabReselection, selection.count)
        }
    }

    private let target = "R12"

    private func longList() throws -> OrderVisualStub.Script {
        let item = try XCTUnwrap(OrderVisualData.items(OrderVisualData.page("history")).first)
        let rows = (0..<24).map { index in
            OrderVisualData.change(item, [
                "order_id": "R\(index)", "order_no": String(format: "37412345678900%05d", index), "image_url": NSNull(),
            ])
        }
        let data: [String: Any] = ["items": rows, "next_cursor": NSNull(), "earliest_visible_date": NSNull()]
        return OrderVisualStub.Script(pages: ["self": .data(data)])
    }

    func testReselectAtTopCancelsQueuedRestoreAndPersistsEvenWithoutAnyScrollEvent() async throws {
        try await drive(reselect: true)
    }

    func testOrdinaryMountStillExecutesQueuedAlignmentOnce() async throws {
        try await drive(reselect: false)
    }

    private func drive(reselect: Bool) async throws {
        let host = try fresh(longList())
        let page = host.orders.listPage(RouteDestination(route: "OrderList"))
        let controller = page.controller
        controller.restore(OrderConditions(scope: "self", platform: "taobao"))
        controller.start()
        await waitUntil { controller.snapshot.phase == .content }
        let query = controller.snapshot.query
        XCTAssertEqual(query.platform, "taobao")
        XCTAssertEqual(controller.snapshot.items.count, 24)
        page.anchor.begin(target: target)
        var queued: [@MainActor () -> Void] = []
        page.nextLoop = { queued.append($0) }
        page.onStateChange()
        let signal = Selection()
        let canvas = A11yCanvas(AnyView(Screen(selection: signal, page: page)))
        defer { canvas.close() }
        await canvas.pump()
        let scroll = try XCTUnwrap(OrderListVisualReviewR2Tests.listScrollView(in: canvas.window))
        XCTAssertEqual(scroll.contentOffset.y, -scroll.adjustedContentInset.top, accuracy: 1)
        XCTAssertEqual(host.orders.restorer.stored?.anchor, target)
        XCTAssertTrue(page.anchor.aligning, "目标已经装载，恢复正等下一轮主循环")
        XCTAssertEqual(queued.count, 1)
        let align = try XCTUnwrap(queued.first)
        let reads = OrderVisualStub.orderRequests.count
        if reselect {
            signal.count += 1
            await canvas.pump()
            XCTAssertFalse(page.anchor.restoring, "重选应立即作废旧任务，即使滚动偏移没有改变")
            XCTAssertFalse(page.anchor.aligning)
            try assertPersistedTop(host, conditions: query.conditions)
        }
        align()
        await canvas.pump()
        XCTAssertEqual(page.mounts, 1)
        XCTAssertEqual(controller.snapshot.query, query)
        XCTAssertEqual(OrderVisualStub.orderRequests.count, reads)
        XCTAssertEqual(page.anchor.moves, reselect ? 0 : 1)
        if reselect {
            XCTAssertEqual(scroll.contentOffset.y, -scroll.adjustedContentInset.top, accuracy: 1)
            host.orders.sceneEnteredBackground()
            try assertPersistedTop(host, conditions: query.conditions)
        } else {
            XCTAssertGreaterThan(scroll.contentOffset.y + scroll.adjustedContentInset.top, 200)
        }
    }

    private func assertPersistedTop(_ host: OrderVisualHost, conditions: OrderConditions) throws {
        let page = try XCTUnwrap(host.orders.listConfig)
        let owner = page.controller.owner
        let cache = OrderCacheStore(root: host.orders.cache.root)
        cache.partitionedByLoginEpoch = true
        let reader = OrderPageRestorer(file: cache.pageState, unit: cache)
        reader.partitionKey = { cache.partitionKey(account: $0, loginEpoch: $1) }
        let record = try XCTUnwrap(reader.decide(account: owner.account, loginEpoch: owner.loginEpoch))
        XCTAssertEqual(record.conditions, conditions)
        let first = try XCTUnwrap(page.controller.snapshot.items.first?.orderId)
        XCTAssertTrue(record.anchor == nil || record.anchor == first, "重新读取磁盘记录不能再跳到原来的中间卡片")
        XCTAssertTrue(page.anchor.recorded == nil || page.anchor.recorded == first, "切走再切回时也不再恢复旧卡片")
    }
}

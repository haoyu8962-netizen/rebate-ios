import Combine
@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import OrderCore
import Orders
import Router
import UIKit
import XCTest

/// FU-IOS-0712：身份暂时不可读时不采用、不写入。同一身份恢复后只补做原来的读取。
@MainActor
final class OrderRetryIdentityTests: OrderAmountRetryCase {
    private enum FailurePoint { case activation, response }

    @MainActor
    private struct Screen {
        let order: RetryOrder
        let list: OrderListController
        let detail: OrderDetailController?
        let initial: OrderListSnapshot
        let original: OrderDetail?
        let cachedList: CachedOrderList
        let cachedDetail: CachedOrderDetail?
        let routes: [UUID]

        var container: String {
            detail == nil ? order.card : "order.amounts"
        }

        var amount: String {
            detail == nil ? order.card + ".amount.right" : "orderDetail.amount.rebate"
        }
    }

    func testListRetryWaitsForTheSameIdentityWithoutReloadingTheFirstPage() async throws {
        try await recover(showDetail: false, failure: .activation)
    }

    func testDetailRetryWaitsForTheSameIdentityWithoutReplacingTheOrder() async throws {
        try await recover(showDetail: true, failure: .activation)
    }

    func testListReplyWithUnconfirmedIdentityIsDiscardedBeforeReadingThatOrderAgain() async throws {
        try await recover(showDetail: false, failure: .response)
    }

    func testDetailReplyWithUnconfirmedIdentityIsDiscardedBeforeReadingThatOrderAgain() async throws {
        try await recover(showDetail: true, failure: .response)
    }

    private func screen(showDetail: Bool) async throws -> Screen {
        let order = try RetryOrder()
        let list = try await mountList(order)
        list.updateSearchText("本机未提交的水杯")
        let detail: OrderDetailController? = if showDetail {
            try await mountDetail(order)
        } else {
            nil
        }
        let owner = list.owner
        let cache = fixture.orders.cache
        let cachedList = try XCTUnwrap(cache.readList(account: owner.account, loginEpoch: owner.loginEpoch,
                                                      scope: order.scope))
        let cachedDetail = cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: order.id)
        XCTAssertEqual(cachedDetail != nil, showDetail)
        XCTAssertEqual(list.ownerCheck, .current)
        if let detail {
            XCTAssertEqual(detail.owner, owner)
            XCTAssertFalse(try XCTUnwrap(detail.snapshot.detail).timeline.isEmpty)
        }
        // 不改变订单日期。即使错误重取返回相同内容，也能从缓存的 fetchedAt 发现覆盖。
        let later = fixture.orders.now() + 45000
        fixture.orders.clock = { later }
        var trap = order.complete
        trap["title"] = "整页误重取的本机商品"
        trap["display_status"] = "CREDITED"
        trap["pay_amount_fen"] = 8123
        script.ok("GET /v1/orders", try order.listJSON(target: trap))
        return Screen(order: order, list: list, detail: detail, initial: list.snapshot,
                      original: detail?.snapshot.detail, cachedList: cachedList, cachedDetail: cachedDetail,
                      routes: routeIDs)
    }

    private func recover(showDetail: Bool, failure: FailurePoint) async throws {
        let page = try await screen(showDetail: showDetail)
        defer { fixture.store.stopFailing() }
        let target = page.order
        var expected = page.initial.items
        let index = try XCTUnwrap(expected.firstIndex { $0.orderId == target.id })
        expected[index] = target.wanted.summary
        let allowed = expected
        let listWatch = page.list.$snapshot.sink { state in
            XCTAssertEqual(state.phase, .content)
            XCTAssertEqual(state.query, page.initial.query)
            XCTAssertEqual(state.searchText, page.initial.searchText)
            XCTAssertTrue(state.items == page.initial.items || state.items == allowed, "只允许原单的两格金额变化")
        }
        let detailWatch = page.detail?.$snapshot.sink { state in
            XCTAssertEqual(state.phase, .content)
            XCTAssertTrue(state.detail == page.original || state.detail == target.wanted, "禁止整单资料、说明或时间线被替换")
        }
        defer {
            detailWatch?.cancel()
            listWatch.cancel()
            assertCaches(page)
        }
        try await interrupt(page, at: failure)
        let tap = try await resume(page)
        finish(tap, with: try target.repair())
        await waitForAmount(page.amount, value: OrderVisualData.money(450), in: page.container)
        fixture.orders.checkSession()
        await canvas.pump()
        assertSingle(tap, order: target)
        XCTAssertEqual(page.list.snapshot.items, expected)
        XCTAssertEqual(page.list.snapshot.nextCursor, page.initial.nextCursor)
        XCTAssertTrue(fixture.orders.listConfig?.controller === page.list)
        if let detail = page.detail {
            let id = try XCTUnwrap(page.routes.last)
            XCTAssertTrue(fixture.orders.details[id]?.controller === detail)
            XCTAssertEqual(detail.snapshot.detail, target.wanted)
            XCTAssertEqual(probe["orderDetail.amount.paid"]?.text, OrderVisualData.money(3990))
        }
        XCTAssertFalse(stops.contains { $0.contains("不得替换原商品资料") || $0.contains("整页误重取的本机商品") })
        XCTAssertTrue(stops.contains { $0.contains(OrderVisualData.money(450)) })
        XCTAssertEqual(calls.filter { $0.path == "/v1/orders" }.count, 1)
    }

    private func interrupt(_ page: Screen, at point: FailurePoint) async throws {
        let baseline: Int
        let store = fixture.store
        let reads: Int
        switch point {
        case .activation:
            let button = try retry(in: page.container)
            baseline = calls.count
            reads = store.reads
            store.failReads(fromNth: 1)
            XCTAssertTrue(A11yTree.activate(button))
        case .response:
            let tap = try await begin(page.order, detail: page.detail != nil)
            baseline = calls.count
            var stale = page.order.complete
            stale["pay_amount_fen"] = 8710
            stale["est_rebate_fen"] = 863
            reads = store.reads
            store.failReads(fromNth: 1)
            finish(tap, with: try page.order.reply(stale))
        }
        await waitUntil("金额请求未完成身份核对") {
            store.reads > reads && page.list.inFlight == 0 && (page.detail?.inFlight ?? 0) == 0
        }
        fixture.orders.checkSession()
        await canvas.pump()
        XCTAssertEqual(page.list.ownerCheck, .unknown)
        if let detail = page.detail {
            XCTAssertEqual(detail.ownerCheck, .unknown)
        }
        XCTAssertEqual(calls.count, baseline, "身份未确认不能继续读取")
        assertUnchanged(page)
    }

    private func resume(_ page: Screen) async throws -> Attempt {
        let baseline = calls.count
        script.on("GET " + page.order.path, .hold)
        fixture.store.stopFailing()
        fixture.orders.checkSession()
        fixture.orders.checkSession()
        XCTAssertEqual(page.list.ownerCheck, .current)
        await waitUntil("身份确认后必须补做当前这一笔的金额请求") { self.calls.count > baseline }
        await canvas.pump()
        let requests = calls.dropFirst(baseline)
        XCTAssertEqual(requests.map(\.path), [page.order.path], "重复核对也只能读这一笔一次")
        assertUnchanged(page)
        let request = try XCTUnwrap(requests.first { $0.path == page.order.path })
        await waitUntil("确认后的本笔读取应先等待放行") { WalletStubProtocol.heldIds.contains(request.id) }
        let tap = Attempt(request: request, baseline: baseline, path: page.routes, container: page.container)
        assertSingle(tap, order: page.order)
        return tap
    }

    private func assertUnchanged(_ page: Screen) {
        XCTAssertFalse(page.list.isLeft)
        XCTAssertEqual(page.list.snapshot.items, page.initial.items)
        XCTAssertEqual(page.detail?.snapshot.detail, page.original)
        XCTAssertEqual(routeIDs, page.routes)
        XCTAssertEqual(copies, 0)
        XCTAssertNil(probe[page.amount])
        let discarded = OrderVisualData.money(863)
        XCTAssertFalse(stops.contains { $0.contains(discarded) })
        XCTAssertFalse(A11yPostTap.announcements.contains { $0.text?.contains(discarded) == true })
        assertCaches(page)
    }

    private func assertCaches(_ page: Screen) {
        let owner = page.list.owner
        let cache = fixture.orders.cache
        XCTAssertEqual(cache.readList(account: owner.account, loginEpoch: owner.loginEpoch, scope: page.order.scope),
                       page.cachedList)
        XCTAssertEqual(cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: page.order.id),
                       page.cachedDetail)
    }
}

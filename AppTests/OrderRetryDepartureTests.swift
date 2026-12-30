@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import OrderCore
import Orders
import Router
import UIKit
import XCTest

/// 身份恢复会检查仍被持有的所有页面。已经离开原页面或弃用原查询时，不能替用户再点旧按钮。
@MainActor
final class OrderRetryDepartureTests: OrderAmountRetryCase {
    private let area = "order.amounts"

    func testUnconfirmedListRetryDoesNotResumeBehindAnotherDetail() async throws {
        try await coverBeforeConfirmation(fromDetail: false)
    }

    func testUnconfirmedDetailRetryDoesNotResumeBehindAnotherDetail() async throws {
        try await coverBeforeConfirmation(fromDetail: true)
    }

    func testPoppingAnUnconfirmedDetailDropsItsRetryBeforeIdentityReturns() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let detail = try await mountDetail(order)
        let previous = try XCTUnwrap(detail.snapshot.detail)
        let before = list.snapshot
        let owner = detail.owner
        let cache = fixture.orders.cache
        let cached = try XCTUnwrap(cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch,
                                                    orderId: order.id))
        defer { fixture.store.stopFailing() }
        let baseline = try await tapWhileUnknown(order, in: area)
        XCTAssertEqual(detail.ownerCheck, .unknown)
        fixture.routing.router.path.removeAll()
        XCTAssertTrue(detail.isLeft)
        canvas.close()
        fixture.store.stopFailing()
        fixture.orders.checkSession()
        await quietWindow(0.5)
        XCTAssertEqual(calls.count, baseline)
        XCTAssertTrue(routeIDs.isEmpty)
        XCTAssertEqual(detail.snapshot.detail, previous)
        XCTAssertEqual(list.snapshot.items, before.items)
        XCTAssertEqual(cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: order.id),
                       cached)
        assertNoObsoleteFeedback()
    }

    func testSubmittingANewSearchWhileUnknownCannotReplayRetryOnTheSameRow() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let initial = list.snapshot
        defer { fixture.store.stopFailing() }
        let baseline = try await tapWhileUnknown(order, in: order.card)
        XCTAssertEqual(list.ownerCheck, .unknown)
        list.updateSearchText("水杯")
        XCTAssertTrue(list.submitSearch())
        XCTAssertGreaterThan(list.snapshot.query.round, initial.query.round)
        XCTAssertEqual(list.snapshot.query.keyword, "水杯")
        XCTAssertTrue(list.snapshot.identityPending)
        XCTAssertEqual(calls.count, baseline)
        fixture.store.stopFailing()
        fixture.orders.checkSession()
        await waitForCard(order)
        await canvas.pump()
        fixture.orders.checkSession()
        await canvas.pump()
        let reads = calls.dropFirst(baseline)
        XCTAssertEqual(reads.map(\.path), ["/v1/orders"], "只能补取用户当前的查询")
        let request = try XCTUnwrap(reads.first)
        XCTAssertEqual(request.method, "GET")
        var parts = URLComponents()
        parts.percentEncodedQuery = request.query
        XCTAssertEqual(parts.queryItems?.first { $0.name == "q" }?.value, "水杯")
        XCTAssertEqual(list.snapshot.items, initial.items)
        XCTAssertEqual(list.snapshot.query.keyword, "水杯")
        XCTAssertFalse(list.snapshot.identityPending)
        assertNoObsoleteFeedback()
        try await waitForRetry(order.card)
        let actual = try await begin(order)
        finish(actual, with: try order.repair())
        await waitForAmount(order.card + ".amount.right", value: OrderVisualData.money(450), in: order.card)
        assertSingle(actual, order: order)
    }

    private func coverBeforeConfirmation(fromDetail: Bool) async throws {
        let order = try RetryOrder()
        let other = try RetryOrder(.reversed)
        let list = try await mountList(order)
        let old: OrderDetailController? = if fromDetail {
            try await mountDetail(order)
        } else {
            nil
        }
        let previous = old?.snapshot.detail
        let before = list.snapshot
        let path = routeIDs
        let owner = list.owner
        let cache = fixture.orders.cache
        let cached = cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: order.id)
        XCTAssertEqual(cached != nil, fromDetail)
        defer { fixture.store.stopFailing() }
        let baseline = try await tapWhileUnknown(order, in: fromDetail ? area : order.card)
        XCTAssertEqual(list.ownerCheck, .unknown)
        await detach(list, old: old, route: path)
        fixture.store.stopFailing()
        let current = try await mountDetail(other)
        fixture.orders.checkSession()
        await canvas.pump()
        XCTAssertEqual(Array(routeIDs.dropLast()), path)
        XCTAssertEqual(current.owner, owner)
        XCTAssertEqual(list.ownerCheck, .current)
        XCTAssertTrue(fixture.orders.listConfig?.controller === list)
        if let old {
            let id = try XCTUnwrap(path.last)
            XCTAssertTrue(fixture.orders.details[id]?.controller === old)
            XCTAssertFalse(old.isLeft)
            XCTAssertEqual(old.snapshot.detail, previous)
            XCTAssertNil(old.snapshot.toast)
        }
        XCTAssertEqual(calls.dropFirst(baseline).map(\.path), [other.path])
        XCTAssertEqual(list.snapshot.query, before.query)
        XCTAssertEqual(list.snapshot.items, before.items)
        XCTAssertNil(list.snapshot.toast)
        XCTAssertEqual(cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: order.id),
                       cached)
        assertNoObsoleteFeedback()
        try await waitForRetry(area)
        let tap = try await begin(other, detail: true)
        finish(tap, with: try other.repair())
        await waitForAmount("orderDetail.amount.rebate", value: OrderVisualData.money(-800), in: area)
        assertSingle(tap, order: other)
        XCTAssertEqual(current.snapshot.detail, other.wanted)
        XCTAssertEqual(list.snapshot.items, before.items)
    }

    private func detach(_ list: OrderListController, old: OrderDetailController?, route path: [UUID]) async {
        // 只移走原画面，保留原控制器。原详情没有出栈，后续的 checkSession 仍会遍历它。
        canvas.close()
        await quietWindow(0.2)
        XCTAssertTrue(canvas.window.isHidden)
        XCTAssertNil(canvas.window.rootViewController)
        XCTAssertEqual(routeIDs, path)
        XCTAssertFalse(list.isLeft)
        if let old {
            XCTAssertFalse(old.isLeft)
            XCTAssertEqual(old.ownerCheck, .unknown)
        }
    }

    private func tapWhileUnknown(_ order: RetryOrder, in container: String) async throws -> Int {
        let node = try retry(in: container)
        let baseline = calls.count
        let path = routeIDs
        script.on("GET " + order.path, try order.repair())
        let reads = fixture.store.reads
        fixture.store.failReads(fromNth: 1)
        A11yPostTap.clear()
        XCTAssertTrue(A11yTree.activate(node))
        await waitUntil("点击时应核对原订单的身份") { self.fixture.store.reads > reads }
        await canvas.pump()
        XCTAssertEqual(calls.count, baseline)
        XCTAssertEqual(routeIDs, path)
        XCTAssertEqual(copies, 0)
        A11yPostTap.clear()
        return baseline
    }

    private func assertNoObsoleteFeedback() {
        XCTAssertEqual(copies, 0)
        XCTAssertFalse(A11yPostTap.announcements.contains { $0.text == "订单金额已更新" })
        if !canvas.window.isHidden {
            XCTAssertFalse(stops.contains { $0.contains("不得替换原商品资料") })
        }
    }
}

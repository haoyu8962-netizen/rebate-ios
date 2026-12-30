import ClientCore
@testable import Couli
import Foundation
import OrderCore
import Orders
import Router
import SwiftUI
import UIKit
import XCTest

/// V-3 的局部重试结果属于当前页面上这一次操作。首进也可能得到相同的空态，不能按 phase 统一补播。
@MainActor
final class OrderDetailGoneAnnouncementTests: OrderAmountRetryCase {
    func testMissingOwnAmountsAnnounceOnlyTheVisibleEmptyTitleOnce() async throws {
        try await verifyRetry(try RetryOrder(), hidden: false)
    }

    func testMissingSharedAmountsDoNotSpeakTheMaskedNumberOrHiddenIncome() async throws {
        try await verifyRetry(try RetryOrder(.shared), hidden: true)
    }

    func testFirstLoadWithoutReceiptShowsEmptyWithoutAnnouncingARetry() async throws {
        try await verifyFirstLoad(cached: false)
    }

    func testFirstLoadWithAnOlderReceiptCannotRevealItOrAnnounceARetry() async throws {
        try await verifyFirstLoad(cached: true)
    }

    func testLeavingBeforeTheResponseSuppressesEmptyAndPreservesBothReceipts() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let controller = try await mountDetail(order)
        let rows = list.snapshot.items
        let original = try XCTUnwrap(controller.snapshot.detail)
        let owner = controller.owner
        let receipt = try XCTUnwrap(cachedDetail(owner, order))
        let page = try XCTUnwrap(cachedPage(owner, order))
        let tap = try await begin(order, detail: true)
        advanceClock()
        fixture.routing.router.path.removeAll()
        XCTAssertTrue(controller.isLeft)
        canvas.close()
        A11yPostTap.clear()
        finish(tap, with: .envelope(code: 30701, data: "{}", headers: [:]))
        await quietWindow(0.6)
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "\(A11yPostTap.announcements)")
        XCTAssertEqual(controller.snapshot.detail, original)
        XCTAssertNotEqual(controller.snapshot.phase, .empty)
        XCTAssertEqual(list.snapshot.items, rows)
        XCTAssertEqual(cachedDetail(owner, order), receipt)
        XCTAssertEqual(cachedPage(owner, order), page)
        XCTAssertTrue(routeIDs.isEmpty)
        XCTAssertEqual(calls.count, tap.baseline + 1)
        XCTAssertEqual(copies, 0)
    }

    func testCoveredDetailCannotAnnounceOverAnotherOrderWhileStillInTheStack() async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let old = try await mountDetail(order)
        let original = try XCTUnwrap(old.snapshot.detail)
        let receipt = try XCTUnwrap(cachedDetail(old.owner, order))
        let tap = try await begin(order, detail: true)
        let current = try await mountDetail(RetryOrder(.reversed))
        let top = try XCTUnwrap(current.snapshot.detail)
        XCTAssertNotEqual(top.summary.orderId, order.id)
        XCTAssertEqual(Array(routeIDs.dropLast()), tap.path)
        XCTAssertFalse(old.isLeft)
        XCTAssertTrue(old.ownerCurrent)
        let path = routeIDs
        let rows = list.snapshot.items
        let requests = calls.count
        advanceClock()
        A11yPostTap.clear()
        finish(tap, with: .envelope(code: 30701, data: "{}", headers: [:]))
        await waitUntil("被覆盖详情的旧请求应结束") { old.inFlight == 0 }
        await canvas.pump(0.5)
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "\(A11yPostTap.announcements)")
        XCTAssertEqual(old.snapshot.detail, original)
        XCTAssertEqual(cachedDetail(old.owner, order), receipt)
        XCTAssertEqual(current.snapshot.detail, top)
        XCTAssertEqual(current.snapshot.phase, .content)
        _ = try retry(in: "order.amounts")
        XCTAssertEqual(list.snapshot.items, rows)
        XCTAssertEqual(routeIDs, path)
        XCTAssertEqual(calls.count, requests)
        XCTAssertEqual(copies, 0)
    }

    private func verifyRetry(_ order: RetryOrder, hidden: Bool) async throws {
        let list = try await mountList(order, hidden: hidden)
        let controller = try await mountDetail(order)
        let initial = try XCTUnwrap(controller.snapshot.detail?.summary)
        XCTAssertNil(initial.payAmountFen)
        XCTAssertNil(initial.estRebateFen)
        let owner = controller.owner
        let receipt = try XCTUnwrap(cachedDetail(owner, order))
        let page = try XCTUnwrap(cachedPage(owner, order))
        let before = list.snapshot
        let neighbor = try XCTUnwrap(before.items.last)
        XCTAssertEqual(neighbor.orderId, order.id + "2")
        XCTAssertNotNil(neighbor.estRebateFen)
        let title = fixture.orders.texts.text("error.30701")
        let tap = try await begin(order, detail: true, twice: true)
        XCTAssertEqual(controller.snapshot.phase, .content)
        XCTAssertFalse(A11yPostTap.announcements.contains { $0.text == title })
        advanceClock()
        A11yPostTap.clear()
        finish(tap, with: .envelope(code: 30701, data: "{}", headers: [:]))
        await checkEmpty(controller, order: order, title: title)
        let spoken = await A11yAudit.waitAnnouncement(containing: title)
        XCTAssertEqual(spoken?.text, title)
        if spoken != nil {
            A11yAudit.finishAnnouncement(title)
        }
        // 页面仍然可见，更新环境后同一结果不能重播、复原旧内容或产生新的读取。
        fixture.orders.mask.toggle()
        await canvas.pump(0.5)
        XCTAssertEqual(A11yPostTap.announcements.map { $0.text ?? "" }, [title])
        XCTAssertEqual(controller.snapshot.phase, .empty)
        XCTAssertNil(controller.snapshot.detail)
        XCTAssertEqual(stops.filter { $0 == title }, [title])
        XCTAssertEqual(list.snapshot.query, before.query)
        XCTAssertEqual(list.snapshot.items.filter { $0.orderId == neighbor.orderId }, [neighbor])
        if let row = list.snapshot.items.first(where: { $0.orderId == order.id }) {
            XCTAssertNil(row.payAmountFen)
            XCTAssertNil(row.estRebateFen)
        }
        // 允许作废旧详情，若仍在缓存则不得重写内容或刷新其时间。
        if let current = cachedDetail(owner, order) {
            XCTAssertEqual(current, receipt)
        }
        XCTAssertEqual(cachedPage(owner, order), page)
        assertSingle(tap, order: order)
    }

    private func verifyFirstLoad(cached: Bool) async throws {
        let order = try RetryOrder()
        let list = try await mountList(order)
        let owner = list.owner
        let original = list.snapshot.items
        if cached {
            let stamp = fixture.orders.clock() - 60_000
            fixture.orders.cache.writeDetail(account: owner.account, loginEpoch: owner.loginEpoch,
                                             detail: order.wanted, fetchedAt: stamp)
        }
        let receipt = cachedDetail(owner, order)
        XCTAssertEqual(receipt != nil, cached)
        let title = fixture.orders.texts.text("error.30701")
        script.fail("GET " + order.path, 30701, data: "{}")
        A11yPostTap.clear()
        let router = fixture.routing.router
        router.open(RouteRequest(route: "OrderDetail", values: ["order_id": .string(order.id)], from: .inApp))
        let destination = try XCTUnwrap(router.path.last)
        XCTAssertEqual(destination.route, "OrderDetail")
        mount(NavigationStack(path: .constant([destination])) {
            Color.clear.navigationDestination(for: RouteDestination.self) { OrderDetailRouteView(destination: $0) }
        })
        let ready = await canvas.wait { nodes in nodes.contains { $0.isElement && $0.label == title } }
        XCTAssertTrue(ready, A11yTree.dump(elements))
        let controller = try XCTUnwrap(fixture.orders.details[destination.id]?.controller)
        await checkEmpty(controller, order: order, title: title)
        await canvas.pump(0.5)
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "\(A11yPostTap.announcements)")
        XCTAssertEqual(router.path.last?.id, destination.id)
        XCTAssertEqual(calls.filter { $0.path == order.path }.map(\.method), ["GET"])
        XCTAssertEqual(list.snapshot.items, original)
        if let current = cachedDetail(owner, order) {
            XCTAssertEqual(current, receipt)
        }
        XCTAssertEqual(copies, 0)
    }

    private func checkEmpty(_ controller: OrderDetailController, order: RetryOrder, title: String) async {
        XCTAssertFalse(title.isEmpty)
        XCTAssertNotEqual(title, "error.30701")
        let ready = await canvas.wait { nodes in
            controller.snapshot.phase == .empty && nodes.contains { $0.isElement && $0.label == title }
        }
        XCTAssertTrue(ready, A11yTree.dump(elements))
        await canvas.pump()
        XCTAssertNil(controller.snapshot.detail)
        XCTAssertNil(controller.snapshot.staleAt)
        XCTAssertEqual(controller.snapshot.error?.actionRaw, OrderErrorKind.empty30701)
        XCTAssertEqual(controller.snapshot.error?.textKey, "error.30701")
        XCTAssertNil(controller.amountTicket)
        XCTAssertFalse(controller.retry())
        XCTAssertFalse(controller.refresh())
        XCTAssertFalse(controller.snapshot.refreshing)
        XCTAssertEqual(stops.filter { $0 == title }, [title])
        XCTAssertTrue(elements.contains { $0.label == title && $0.traits.contains(.header) })
        XCTAssertFalse(elements.contains {
            $0.id == "order.copy" || $0.id == "orderDetail.status" || $0.inside("order.amounts") ||
                $0.id == "order.amount.retry" || ($0.isButton && $0.label == "重试")
        })
        let row = order.wanted.summary
        let numbers = [row.orderNo, row.maskedOrderNo].compactMap(\.self)
        let amounts = [row.payAmountFen, row.estRebateFen].compactMap(\.self).map(OrderVisualData.money)
        let forbidden = numbers + amounts + ["****", "金额已隐藏", fixture.orders.texts.text("order_amount.updated.a11y")]
        let exposed = elements.map { $0.label + " " + $0.value } + A11yPostTap.announcements.compactMap(\.text)
        for token in forbidden where !token.isEmpty {
            XCTAssertFalse(exposed.contains { $0.contains(token) }, "空态不应展示或播出 \(token)")
        }
    }

    private func cachedDetail(_ owner: OrderOwner, _ order: RetryOrder) -> CachedOrderDetail? {
        fixture.orders.cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: order.id)
    }

    private func cachedPage(_ owner: OrderOwner, _ order: RetryOrder) -> CachedOrderList? {
        fixture.orders.cache.readList(account: owner.account, loginEpoch: owner.loginEpoch, scope: order.scope)
    }

    private func advanceClock() {
        let later = fixture.orders.clock() + 60_000
        fixture.orders.clock = { later }
    }
}

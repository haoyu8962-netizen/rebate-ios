@testable import Couli
import Foundation
import OrderCore
import Orders
import Router
import XCTest

/// BR-ID-30 / G10。用同一份登录凭据和磁盘目录重建 AppOrders，断网时只能读回仍然可见的订单。
@MainActor
final class OrderFundsVisibilityTests: OrderVisualTestCase {
    private func start() throws -> OrderVisualHost {
        var script = try listScript(self: "history")
        script.details = try [
            "C": .data(OrderVisualData.detail("detail_estimated")),
            "H": .data(OrderVisualData.detail("detail_settled")),
            "OTHER": .data(OrderVisualData.detail("detail_share")),
        ]
        return try fresh(script)
    }

    private func restart(_ host: OrderVisualHost, offline: Bool = true) -> AppOrders {
        OrderVisualStub.update { $0.offline = offline }
        let fixture = host.fixture
        let disk = OrderCacheStore(root: host.orders.cache.root)
        return AppOrders(
            network: fixture.network, config: fixture.config, routing: fixture.routing, login: fixture.login,
            cleaner: OrderCacheCleaner(store: disk), defaults: defaults,
            credentialsReadable: { fixture.runner.credentialsReadable }
        )
    }

    private func open(_ id: String, on orders: AppOrders) async throws -> OrderDetailController {
        let router = orders.router
        router.open(RouteRequest(route: "OrderDetail", values: ["order_id": .string(id)], from: .inApp))
        let destination = try XCTUnwrap(router.path.last)
        XCTAssertEqual(destination.route, "OrderDetail")
        let controller = orders.detailPage(destination).controller
        XCTAssertEqual(controller.orderId, id)
        controller.start()
        await waitUntil("详情读取未结算") { controller.inFlight == 0 && controller.snapshot.phase != .loading }
        return controller
    }

    private func list(_ orders: AppOrders, scope: String = "self") async -> OrderListPageConfig {
        let page = orders.listPage(RouteDestination(route: "OrderList", params: ["scope": .string(scope)]))
        page.controller.start()
        await waitUntil("列表读取未结算") {
            page.controller.inFlight == 0 && ![.idle, .loading].contains(page.controller.snapshot.phase)
        }
        return page
    }

    private func cached(_ orders: AppOrders, _ owner: OrderOwner, _ id: String) -> CachedOrderDetail? {
        orders.cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: id)
    }

    private func rows(_ orders: AppOrders, _ owner: OrderOwner, _ scope: String) -> CachedOrderList? {
        orders.cache.readList(account: owner.account, loginEpoch: owner.loginEpoch, scope: scope)
    }

    private func revoke(_ controller: OrderDetailController) async {
        let id = controller.orderId
        OrderVisualStub.update { $0.details[id] = .error(30701) }
        let before = OrderVisualStub.orderRequests.count
        XCTAssertTrue(controller.refresh())
        await waitUntil("刷新未结算") { !controller.snapshot.refreshing && controller.inFlight == 0 }
        XCTAssertEqual(controller.snapshot.phase, .empty)
        XCTAssertEqual(controller.snapshot.error?.textKey, "error.30701")
        XCTAssertNil(controller.snapshot.detail)
        XCTAssertNil(controller.snapshot.staleAt)
        XCTAssertFalse(controller.retry())
        XCTAssertFalse(controller.refresh())
        XCTAssertEqual(OrderVisualStub.orderRequests.dropFirst(before).map(\.path), ["/v1/orders/\(id)"])
    }

    func testRefresh30701PreventsOfflineDetailAndCopyButPreservesOtherSettledOrder() async throws {
        let host = try start()
        let orders = host.orders
        let valid = try await open("H", on: orders)
        let owner = valid.owner
        XCTAssertTrue(orders.cache.partitionedByLoginEpoch)
        XCTAssertNotNil(owner.loginEpoch)
        let settled = try XCTUnwrap(cached(orders, owner, "H"))
        XCTAssertEqual(settled.detail.summary.actualFen, 320)
        orders.router.path.removeAll()
        let page = try await open("C", on: orders)
        XCTAssertEqual(page.owner, owner)
        let original = try XCTUnwrap(page.copyTicket())
        XCTAssertNotNil(cached(orders, owner, "C"))
        var writes: [String] = []
        page.copy = { writes.append($0); return true }
        await revoke(page)
        page.copyOrderNo(original, rendered: original.orderNo)
        XCTAssertTrue(writes.isEmpty)
        XCTAssertNil(page.copyTicket())
        orders.router.path.removeAll()
        XCTAssertTrue(page.isLeft)

        let offline = restart(host)
        XCTAssertNil(cached(offline, owner, "C"), "明确不可见后，重建存储不能再读到这笔订单")
        XCTAssertEqual(cached(offline, owner, "H"), settled)
        let reopened = try await open("C", on: offline)
        XCTAssertEqual(reopened.owner, owner)
        XCTAssertEqual(reopened.snapshot.phase, .error)
        XCTAssertEqual(reopened.snapshot.error?.actionRaw, OrderErrorKind.networkError)
        XCTAssertNil(reopened.snapshot.detail)
        XCTAssertNil(reopened.copyTicket())
        reopened.copy = { writes.append($0); return true }
        reopened.copyOrderNo(reopened.copyTicket(), rendered: original.orderNo)
        XCTAssertTrue(writes.isEmpty, "断网重进不可把已失效订单号交给写入器")
        offline.router.path.removeAll()
        let other = try await open("H", on: offline)
        XCTAssertEqual(other.snapshot.phase, .stale)
        XCTAssertEqual(other.snapshot.detail, settled.detail)
        XCTAssertEqual(other.snapshot.staleAt, settled.fetchedAt)
    }

    func testRefresh30701RemovesOnlyThisRowFromCoveredAndOfflineListsAndRejectsItsTicket() async throws {
        let host = try start()
        let orders = host.orders
        let page = await list(orders)
        let owner = page.controller.owner
        let initial = try XCTUnwrap(rows(orders, owner, "self"))
        let item = try XCTUnwrap(page.controller.snapshot.items.first { $0.orderId == "C" })
        let ticket = try XCTUnwrap(page.copyTicket(item))
        let remaining = initial.data.items.filter { $0.orderId != "C" }
        XCTAssertFalse(remaining.isEmpty)
        XCTAssertEqual(initial.data.items.count, remaining.count + 1)
        let detail = try await open("C", on: orders)
        XCTAssertEqual(detail.owner, owner)
        let later = initial.fetchedAt + 60_000
        orders.clock = { later }
        var writes: [String] = []
        page.copy = { writes.append($0); return true }
        await revoke(detail)
        orders.router.path.removeAll()
        XCTAssertEqual(page.controller.snapshot.items, remaining, "返回时保留其余订单及原有顺序")
        page.copyOrderNo(ticket, rendered: ticket.orderNo)
        XCTAssertTrue(writes.isEmpty, "被详情盖住前取出的列表票据也必须失效")

        let offline = restart(host)
        let disk = try XCTUnwrap(rows(offline, owner, "self"))
        XCTAssertEqual(disk.data.items, remaining)
        XCTAssertEqual(disk.fetchedAt, initial.fetchedAt, "删除一行不能冒充重新成功取数")
        XCTAssertEqual(disk.data.earliestVisibleDate, initial.data.earliestVisibleDate)
        let reopened = await list(offline)
        XCTAssertEqual(reopened.controller.owner, owner)
        XCTAssertEqual(reopened.controller.snapshot.phase, .stale)
        XCTAssertEqual(reopened.controller.snapshot.items, remaining)
        XCTAssertEqual(reopened.controller.snapshot.staleAt, initial.fetchedAt)
        reopened.copy = { writes.append($0); return true }
        for row in reopened.controller.snapshot.items where row.orderId == item.orderId {
            reopened.copyOrderNo(reopened.copyTicket(row), rendered: ticket.orderNo)
        }
        XCTAssertTrue(writes.isEmpty, "不能从重新加载的列表生成新的有效复制票据")
        let kept = try XCTUnwrap(reopened.controller.snapshot.items.first)
        let allowed = try XCTUnwrap(reopened.copyTicket(kept))
        reopened.copyOrderNo(allowed, rendered: allowed.orderNo)
        XCTAssertEqual(writes, [allowed.orderNo], "其他有效自购单仍可复制")
    }

    func testNewDetail30701AlsoRemovesSharedOrderWithoutDiscardingSelfScope() async throws {
        let host = try start()
        let orders = host.orders
        let ownPage = await list(orders)
        let owner = ownPage.controller.owner
        let owned = try XCTUnwrap(rows(orders, owner, "self"))
        let sharedPage = await list(orders, scope: "share")
        let shared = try XCTUnwrap(rows(orders, owner, "share"))
        let row = try XCTUnwrap(shared.data.items.first { $0.orderId == "OTHER" })
        XCTAssertTrue(row.isShare)
        XCTAssertNil(sharedPage.copyTicket(row))
        let first = try await open(row.orderId, on: orders)
        XCTAssertEqual(first.snapshot.phase, .content)
        XCTAssertNil(first.copyTicket())
        XCTAssertNotNil(cached(orders, owner, row.orderId))
        orders.router.path.removeAll()
        OrderVisualStub.update { $0.details[row.orderId] = .error(30701) }
        let denied = try await open(row.orderId, on: orders)
        XCTAssertEqual(denied.snapshot.phase, .empty)
        XCTAssertFalse(denied.retry())
        orders.router.path.removeAll()
        let offline = restart(host)
        XCTAssertNil(cached(offline, owner, row.orderId))
        XCTAssertEqual(rows(offline, owner, "self"), owned)
        let reopened = await list(offline, scope: "share")
        let rest = shared.data.items.filter { $0.orderId != row.orderId }
        XCTAssertFalse(rest.isEmpty)
        XCTAssertEqual(reopened.controller.snapshot.phase, .stale)
        XCTAssertEqual(reopened.controller.snapshot.items, rest)
        XCTAssertEqual(reopened.controller.snapshot.staleAt, shared.fetchedAt)
        for item in reopened.controller.snapshot.items {
            XCTAssertTrue(item.isShare)
            XCTAssertNil(reopened.copyTicket(item))
        }
    }

    func testDirect30701RemovesLastCachedRowEvenWithoutAnOpenListOrPriorDetail() async throws {
        var script = try listScript(self: "search_self")
        script.details["A"] = .error(30701)
        let host = try fresh(script)
        let initial = await list(host.orders)
        let owner = initial.controller.owner
        let first = try XCTUnwrap(rows(host.orders, owner, "self"))
        XCTAssertEqual(first.data.items.map(\.orderId), ["A"])
        XCTAssertNil(cached(host.orders, owner, "A"))
        let original = try XCTUnwrap(initial.copyTicket(XCTUnwrap(first.data.items.first)))
        host.orders.clearDisplays()

        let direct = restart(host, offline: false)
        XCTAssertNil(direct.listConfig)
        XCTAssertEqual(rows(direct, owner, "self"), first, "详情直达前只有这一笔列表缓存")
        let denied = try await open("A", on: direct)
        XCTAssertEqual(denied.owner, owner)
        XCTAssertEqual(denied.snapshot.phase, .empty)
        direct.router.path.removeAll()

        let offline = restart(host)
        let reopened = await list(offline)
        XCTAssertEqual(reopened.controller.owner, owner)
        XCTAssertTrue(reopened.controller.snapshot.items.isEmpty, "只剩一行的缓存也不能在离线时复活")
        XCTAssertFalse(rows(offline, owner, "self")?.data.items.contains { $0.orderId == "A" } == true)
        var writes: [String] = []
        reopened.copy = { writes.append($0); return true }
        for row in reopened.controller.snapshot.items {
            reopened.copyOrderNo(reopened.copyTicket(row), rendered: original.orderNo)
        }
        XCTAssertTrue(writes.isEmpty)
    }

    func testServerOrTransportFailureCannotRevokePreviouslyVisibleOrder() async throws {
        let host = try start()
        let orders = host.orders
        let page = await list(orders)
        let owner = page.controller.owner
        let detail = try await open("C", on: orders)
        let before = try XCTUnwrap(cached(orders, owner, "C"))
        let existing = try XCTUnwrap(rows(orders, owner, "self"))
        let ticket = try XCTUnwrap(detail.copyTicket())
        for reply in [OrderVisualStub.Reply.error(50001), .malformed, .offline] {
            OrderVisualStub.update { $0.details["C"] = reply }
            XCTAssertTrue(detail.refresh())
            await waitUntil { detail.inFlight == 0 && !detail.snapshot.refreshing }
            XCTAssertEqual(detail.snapshot.phase, .content)
            XCTAssertEqual(detail.snapshot.detail, before.detail)
            XCTAssertEqual(detail.copyTicket(), ticket)
            XCTAssertEqual(cached(orders, owner, "C"), before)
            XCTAssertEqual(rows(orders, owner, "self"), existing)
        }
    }
}

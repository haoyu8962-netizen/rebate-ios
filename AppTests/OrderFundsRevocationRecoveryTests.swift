@testable import Couli
import CouliNetwork
import Foundation
import OrderCore
import Orders
import Router
import Session
import XCTest

/// G10 / BR-ID-30。详情已经收到 30701 后，核身或写盘中断都不能让这一单在同一次登录下重新可见。
@MainActor
final class OrderFundsRevocationRecoveryTests: XCTestCase {
    private let suite = "OrderFundsRevocationRecoveryTests." + UUID().uuidString
    private let script = WalletScript()
    private let path = "GET /v1/orders/C"

    private struct Loaded {
        let fixture: OrdersAppFixture
        let page: OrderListPageConfig
        let detail: OrderDetailController
        let rows: CachedOrderList
        let other: CachedOrderDetail
    }

    override func setUpWithError() throws {
        WalletStubProtocol.reset()
        script.install()
    }

    override func tearDown() {
        WalletStubProtocol.reset()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(suite)
        if manager.fileExists(atPath: directory.path) {
            XCTAssertNoThrow(try manager.removeItem(at: directory))
        }
    }

    private func body(_ fields: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: fields)
        return try XCTUnwrap(String(bytes: data, encoding: .utf8))
    }

    private func open(_ id: String, on orders: AppOrders) async throws -> OrderDetailController {
        orders.router.open(RouteRequest(route: "OrderDetail", values: ["order_id": .string(id)], from: .inApp))
        let destination = try XCTUnwrap(orders.router.path.last)
        let detail = orders.detailPage(destination).controller
        XCTAssertEqual(detail.orderId, id)
        detail.start()
        await waitUntil("详情没有结算") { detail.inFlight == 0 && detail.snapshot.phase != .loading }
        return detail
    }

    private func load() async throws -> Loaded {
        let fixture = try OrdersAppFixture.make(
            suiteName: suite, defaults: XCTUnwrap(UserDefaults(suiteName: suite)),
            configuration: WalletStubProtocol.configuration()
        )
        script.ok("GET /v1/orders", try body(OrderVisualData.page("history")))
        script.ok("GET /v1/orders/H", try body(OrderVisualData.detail("detail_settled")))
        script.ok(path, try body(OrderVisualData.detail("detail_estimated")))
        let orders = fixture.orders
        let page = orders.listPage(RouteDestination(route: "OrderList"))
        let owner = page.controller.owner
        XCTAssertNotNil(owner.loginEpoch)
        XCTAssertTrue(orders.cache.partitionedByLoginEpoch)
        page.controller.start()
        await waitUntil { page.controller.snapshot.phase == .content }
        let rows = try XCTUnwrap(orders.cache.readList(
            account: owner.account,
            loginEpoch: owner.loginEpoch,
            scope: "self"
        ))
        XCTAssertTrue(rows.data.items.contains { $0.orderId == "C" })
        XCTAssertGreaterThan(rows.data.items.count, 1)
        let other = try await open("H", on: orders)
        XCTAssertEqual(other.owner, owner)
        let kept = try XCTUnwrap(orders.cache.readDetail(
            account: owner.account,
            loginEpoch: owner.loginEpoch,
            orderId: "H"
        ))
        XCTAssertEqual(kept.detail.summary.actualFen, 320)
        orders.router.path.removeAll()
        let detail = try await open("C", on: orders)
        XCTAssertEqual(detail.owner, owner)
        XCTAssertNotNil(detail.copyTicket())
        XCTAssertNotNil(orders.cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: "C"))
        return Loaded(fixture: fixture, page: page, detail: detail, rows: rows, other: kept)
    }

    /// 挂住传输之后才装钩子。第一次通过的是详情响应的核对，随后所有读取都失败，不依赖网络层读取凭据的次数。
    private func interruptRevocation(_ loaded: Loaded) async throws {
        let orders = loaded.fixture.orders
        let store = loaded.fixture.store
        script.on(path, .hold)
        XCTAssertTrue(loaded.detail.refresh())
        await waitUntil { WalletStubProtocol.heldIds.count == 1 }
        let request = try XCTUnwrap(WalletStubProtocol.heldIds.first)
        XCTAssertEqual(WalletStubProtocol.requests("GET", "/v1/orders/C").last?.id, request)
        var passed = false
        orders.identityCheckPassed = {
            passed = true
            store.failReads(fromNth: 1)
        }
        defer { orders.identityCheckPassed = nil }
        WalletStubProtocol.release(request, with: .envelope(code: 30701, data: "{}", headers: [:]))
        await waitUntil { loaded.detail.inFlight == 0 && !loaded.detail.snapshot.refreshing }
        XCTAssertTrue(passed, "30701 回调第一次核身确已通过")
        XCTAssertEqual(loaded.detail.ownerCheck, .unknown)
        XCTAssertFalse(loaded.detail.isLeft)
        script.on(path, .disconnect)
        script.on("GET /v1/orders", .disconnect)
    }

    func testFunds30701LosingIdentityAfterFirstCheckRemovesOnlyThisOrderOnRecovery() async throws {
        let loaded = try await load()
        defer { loaded.fixture.store.stopFailing() }
        let page = loaded.page
        let item = try XCTUnwrap(page.controller.snapshot.items.first { $0.orderId == "C" })
        let ticket = try XCTUnwrap(page.copyTicket(item))
        let original = try XCTUnwrap(loaded.detail.copyTicket())
        try await interruptRevocation(loaded)
        loaded.fixture.store.stopFailing()
        loaded.fixture.orders.checkSession()
        await waitUntil { loaded.detail.inFlight == 0 && page.controller.inFlight == 0 }
        XCTAssertEqual(loaded.detail.ownerCheck, .current)
        XCTAssertEqual(loaded.detail.snapshot.phase, .empty)
        XCTAssertEqual(loaded.detail.snapshot.error?.textKey, "error.30701")
        XCTAssertNil(loaded.detail.copyTicket())
        XCTAssertEqual(page.controller.snapshot.items, loaded.rows.data.items.filter { $0.orderId != "C" })
        var writes: [String] = []
        page.copy = { writes.append($0); return true }
        loaded.detail.copy = { writes.append($0); return true }
        page.copyOrderNo(ticket, rendered: ticket.orderNo)
        loaded.detail.copyOrderNo(original, rendered: original.orderNo)
        XCTAssertTrue(writes.isEmpty, "原列表和详情的复制票据都要失效")
        try await assertOfflineRestart(loaded)
    }

    func testFunds30701CannotFollowSameAccountIntoANewLoginAfterInterruptedCheck() async throws {
        try await checkNewLogin(account: "user-a")
    }

    func testFunds30701CannotFollowAnotherAccountAfterInterruptedCheck() async throws {
        try await checkNewLogin(account: "user-b")
    }

    private func checkNewLogin(account: String) async throws {
        let loaded = try await load()
        let fixture = loaded.fixture
        defer { fixture.store.stopFailing() }
        try await interruptRevocation(loaded)
        XCTAssertEqual(loaded.detail.owner.account, "user-a")
        try fixture.tokens.save(access: "next", refresh: "next-refresh", scope: "full", account: account)
        let epoch = try XCTUnwrap(fixture.tokens.loginEpoch)
        XCTAssertNotEqual(epoch, loaded.detail.owner.loginEpoch)
        let response = try OrderVisualData.change(OrderVisualData.detail("detail_estimated"), ["est_rebate_fen": 635])
        let detail = try XCTUnwrap(OrderJSON.detail(response))
        let rows = try XCTUnwrap(OrderJSON.listData(["items": [OrderJSON.encode(detail.summary)]]))
        // 另一存储实例先写新登录的应答，避免写入时顺带清掉旧实例内存里待处理的 30701。
        let cache = OrderCacheStore(root: fixture.orders.cache.root)
        cache.partitionedByLoginEpoch = true
        let time = loaded.rows.fetchedAt + 60_000
        cache.writeDetail(account: account, loginEpoch: epoch, detail: detail, fetchedAt: time)
        cache.writeList(account: account, loginEpoch: epoch, scope: "self", data: rows, fetchedAt: time)
        let saved = try XCTUnwrap(cache.readDetail(account: account, loginEpoch: epoch, orderId: "C"))
        let page = try XCTUnwrap(cache.readList(account: account, loginEpoch: epoch, scope: "self"))
        XCTAssertEqual(saved.detail.summary.estRebateFen, 635)
        XCTAssertEqual(saved.fetchedAt, time)
        XCTAssertEqual(page.data.items.map(\.orderId), ["C"])
        XCTAssertEqual(page.fetchedAt, time)
        fixture.store.stopFailing()
        fixture.orders.checkSession()
        XCTAssertEqual(loaded.detail.snapshot.phase, .cleared)
        XCTAssertTrue(loaded.page.controller.isLeft)
        let disk = OrderCacheStore(root: cache.root)
        disk.partitionedByLoginEpoch = true
        disk.reconcileOwner(account: account, loginEpoch: epoch)
        for reader in [fixture.orders.cache, disk] {
            XCTAssertEqual(reader.readDetail(account: account, loginEpoch: epoch, orderId: "C"), saved)
            XCTAssertEqual(reader.readList(account: account, loginEpoch: epoch, scope: "self"), page)
        }
    }

    func testFunds30701SurvivesReadOnlyCacheAndOfflineRestartWithoutLosingOtherOrders() async throws {
        let loaded = try await load()
        try await revokeWithReadOnlyCache(loaded)
        XCTAssertTrue(FileManager.default.isWritableFile(atPath: loaded.fixture.orders.cache.root.path))
        // 恢复权限后直接重建。禁止先读写旧存储，否则内存中的待删记录可能掩盖重启丢失。
        try await assertOfflineRestart(loaded)
    }

    private func revokeWithReadOnlyCache(_ loaded: Loaded) async throws {
        let manager = FileManager.default
        let store = loaded.fixture.orders.cache
        let owner = loaded.detail.owner
        let key = try XCTUnwrap(store.partitionKey(account: owner.account, loginEpoch: owner.loginEpoch))
        let root = manager.temporaryDirectory.appendingPathComponent(suite).appendingPathComponent("orders")
        guard root.standardizedFileURL.path == store.root.standardizedFileURL.path else {
            return XCTFail("只能修改本用例临时目录的权限")
        }
        let partition = root.appendingPathComponent(key, isDirectory: true)
        let files = try manager.contentsOfDirectory(at: partition, includingPropertiesForKeys: nil)
        let paths = [root, partition] + files
        let modes = try paths.map { url in
            try XCTUnwrap(manager.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
        }
        defer {
            for (url, mode) in zip(paths, modes) {
                XCTAssertNoThrow(try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path))
            }
        }
        for url in paths {
            let mode = url == root || url == partition ? 0o500 : 0o400
            try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            XCTAssertTrue(manager.isReadableFile(atPath: url.path))
            XCTAssertFalse(manager.isWritableFile(atPath: url.path))
        }
        XCTAssertTrue(manager.isWritableFile(atPath: root.deletingLastPathComponent().path))
        XCTAssertThrowsError(try Data([1]).write(to: partition.appendingPathComponent("probe"), options: .atomic))
        XCTAssertEqual(store.readList(account: owner.account, loginEpoch: owner.loginEpoch, scope: "self"), loaded.rows)
        XCTAssertNotNil(store.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: "C"))
        script.fail(path, 30701)
        XCTAssertTrue(loaded.detail.refresh())
        await waitUntil { loaded.detail.inFlight == 0 && !loaded.detail.snapshot.refreshing }
        XCTAssertEqual(loaded.detail.snapshot.phase, .empty)
        XCTAssertEqual(loaded.detail.snapshot.error?.textKey, "error.30701")
        XCTAssertNil(store.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: "C"))
    }

    private func assertOfflineRestart(_ loaded: Loaded) async throws {
        let fixture = loaded.fixture
        let owner = loaded.detail.owner
        script.on(path, .disconnect)
        script.on("GET /v1/orders", .disconnect)
        script.on("GET /v1/orders/H", .disconnect)
        let disk = OrderCacheStore(root: fixture.orders.cache.root)
        let offline = try AppOrders(
            network: fixture.network, config: fixture.config, routing: fixture.routing, login: fixture.login,
            cleaner: OrderCacheCleaner(store: disk), defaults: XCTUnwrap(UserDefaults(suiteName: suite)),
            credentialsReadable: { fixture.runner.credentialsReadable }
        )
        XCTAssertEqual(offline.currentOwner(), owner)
        XCTAssertNil(disk.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: "C"))
        XCTAssertEqual(
            disk.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: "H"),
            loaded.other
        )
        let kept = try XCTUnwrap(disk.readList(account: owner.account, loginEpoch: owner.loginEpoch, scope: "self"))
        let remaining = loaded.rows.data.items.filter { $0.orderId != "C" }
        XCTAssertEqual(kept.data.items, remaining)
        XCTAssertEqual(kept.data.earliestVisibleDate, loaded.rows.data.earliestVisibleDate)
        XCTAssertEqual(kept.fetchedAt, loaded.rows.fetchedAt)
        // 先用新存储核对磁盘，再让旧详情出栈，防止退页时补写导致假通过。
        fixture.orders.router.path.removeAll()
        let page = offline.listPage(RouteDestination(route: "OrderList"))
        page.controller.start()
        await waitUntil { page.controller.inFlight == 0 }
        XCTAssertEqual(page.controller.snapshot.phase, .stale)
        XCTAssertEqual(page.controller.snapshot.items, remaining)
        XCTAssertEqual(page.controller.snapshot.staleAt, loaded.rows.fetchedAt)
        let denied = try await open("C", on: offline)
        XCTAssertEqual(denied.owner, owner)
        XCTAssertEqual(denied.snapshot.phase, .error)
        XCTAssertEqual(denied.snapshot.error?.actionRaw, OrderErrorKind.networkError)
        XCTAssertNil(denied.snapshot.detail)
        XCTAssertNil(denied.copyTicket())
        offline.router.path.removeAll()
        let other = try await open("H", on: offline)
        XCTAssertEqual(other.snapshot.phase, .stale)
        XCTAssertEqual(other.snapshot.detail, loaded.other.detail)
        XCTAssertEqual(other.snapshot.staleAt, loaded.other.fetchedAt)
    }
}

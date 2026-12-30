@testable import Couli
import CouliNetwork
import Foundation
import OrderCore
import Orders
import Router
import Session
import XCTest

/// G10 / BR-ID-30。30701 到达时核身没做完，随后详情退出或进程退出，这一单都不能在同一次登录下重新可见。
/// 其余订单与其他登录的同号订单不受影响。
@MainActor
final class OrderUnconfirmedRevocationTests: XCTestCase {
    private let suite = "OrderUnconfirmedRevocationTests." + UUID().uuidString
    let script = WalletScript()
    private let path = "GET /v1/orders/C"

    @MainActor
    struct Loaded {
        let fixture: OrdersAppFixture
        let page: OrderListPageConfig
        let detail: OrderDetailController
        let rows: CachedOrderList
        let other: CachedOrderDetail

        var owner: OrderOwner {
            detail.owner
        }
    }

    /// 另一次登录在同一目录写入的同号订单。
    struct NextLogin {
        let account: String
        let epoch: String
        let detail: CachedOrderDetail
        let rows: CachedOrderList
    }

    override func setUpWithError() throws {
        WalletStubProtocol.reset()
        script.install()
    }

    override func tearDown() {
        WalletStubProtocol.reset()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
    }

    // MARK: - 首次核身未知，详情退出

    func testFirstCheckUnknownThenLeavingStillHidesOrderAfterIdentityRecovers() async throws {
        let loaded = try await load()
        let fixture = loaded.fixture
        defer { fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        fixture.orders.router.path.removeAll()
        XCTAssertTrue(loaded.detail.isLeft)
        assertOthersKept(in: fixture.orders.cache, loaded)

        fixture.store.stopFailing()
        fixture.orders.checkSession()
        // 直接采用已收到的结果或重新核实都可以，服务端仍答 30701。
        await waitUntil("身份恢复后，已失效订单的详情缓存仍可读") { self.cached("C", in: fixture.orders.cache, loaded) == nil }
        assertHidden(in: fixture.orders.cache, loaded)
        await waitUntil("被盖住的列表仍显示已失效订单") {
            !loaded.page.controller.snapshot.items.contains { $0.orderId == "C" }
        }
        XCTAssertEqual(loaded.page.controller.snapshot.items, remaining(loaded))
        try await assertOffline(relaunch(loaded), loaded)
    }

    func testFirstCheckUnknownThenLeavingCannotTouchNewLoginOfSameAccount() async throws {
        try await checkLeavingBeforeNewLogin(account: "user-a")
    }

    func testFirstCheckUnknownThenLeavingCannotTouchAnotherAccount() async throws {
        try await checkLeavingBeforeNewLogin(account: "user-b")
    }

    private func checkLeavingBeforeNewLogin(account: String) async throws {
        let loaded = try await load()
        let fixture = loaded.fixture
        defer { fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        // 新登录的数据先落盘，再让旧详情退出。退出时的误删也要能看见。
        let next = try seedNextLogin(loaded, account: account)
        fixture.orders.router.path.removeAll()
        XCTAssertTrue(loaded.detail.isLeft)
        assertKept(next, in: diskStore(loaded))

        let sent = WalletStubProtocol.requests("GET", "/v1/orders/C").count
        fixture.store.stopFailing()
        fixture.orders.checkSession()
        await settle()
        assertKept(next, in: fixture.orders.cache)
        assertKept(next, in: diskStore(loaded))
        XCTAssertEqual(WalletStubProtocol.requests("GET", "/v1/orders/C").count, sent, "旧详情不能用新登录补取")
    }

    // MARK: - 首次已确认，二次未知，进程退出

    func testSecondCheckUnknownThenExitHidesOrderOnNextLaunch() async throws {
        let loaded = try await load()
        defer { loaded.fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: true)
        loaded.fixture.store.stopFailing()
        // 旧实例既不核对会话也不出栈，不给它补写的机会。
        let next = try relaunch(loaded)
        XCTAssertEqual(next.currentOwner(), loaded.owner)
        try await assertOffline(next, loaded)
    }

    func testSecondCheckUnknownThenExitHidesOrderWhenNextLaunchReadsIdentityLate() async throws {
        let loaded = try await load()
        defer { loaded.fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: true)
        let next = try relaunch(loaded)
        XCTAssertFalse(next.currentOwner().identityKnown, "前提是重启时凭据仍读不出")
        loaded.fixture.store.stopFailing()
        next.checkSession()
        XCTAssertEqual(next.currentOwner(), loaded.owner)
        try await assertOffline(next, loaded)
    }

    func testSecondCheckUnknownThenExitCannotHideOrderFromNewLoginOfSameAccount() async throws {
        try await checkExitBeforeNewLogin(account: "user-a")
    }

    func testSecondCheckUnknownThenExitCannotHideOrderFromAnotherAccount() async throws {
        try await checkExitBeforeNewLogin(account: "user-b")
    }

    private func checkExitBeforeNewLogin(account: String) async throws {
        let loaded = try await load()
        defer { loaded.fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: true)
        let next = try seedNextLogin(loaded, account: account)
        loaded.fixture.store.stopFailing()
        let orders = try relaunch(loaded)
        XCTAssertEqual(orders.currentOwner().account, account)
        XCTAssertEqual(orders.currentOwner().loginEpoch, next.epoch)
        assertKept(next, in: orders.cache)
        let detail = try await open("C", on: orders)
        XCTAssertEqual(detail.snapshot.phase, .stale)
        XCTAssertEqual(detail.snapshot.detail, next.detail.detail)
    }
}

// MARK: - 准备

extension OrderUnconfirmedRevocationTests {
    func body(_ fields: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: fields)
        return try XCTUnwrap(String(bytes: data, encoding: .utf8))
    }

    func open(_ id: String, on orders: AppOrders) async throws -> OrderDetailController {
        orders.router.open(RouteRequest(route: "OrderDetail", values: ["order_id": .string(id)], from: .inApp))
        let destination = try XCTUnwrap(orders.router.path.last)
        XCTAssertEqual(destination.route, "OrderDetail")
        let detail = orders.detailPage(destination).controller
        XCTAssertEqual(detail.orderId, id)
        detail.start()
        await waitUntil("详情没有结算") { detail.inFlight == 0 && detail.snapshot.phase != .loading }
        return detail
    }

    func load() async throws -> Loaded {
        let fixture = try OrdersAppFixture.make(
            suiteName: suite, defaults: XCTUnwrap(UserDefaults(suiteName: suite)),
            configuration: WalletStubProtocol.configuration()
        )
        script.ok("GET /v1/orders", try body(OrderVisualData.page("history")))
        script.ok("GET /v1/orders/H", try body(OrderVisualData.detail("detail_settled")))
        script.ok(path, try body(OrderVisualData.detail("detail_estimated")))
        let orders = fixture.orders
        let page = orders.listPage(RouteDestination(route: "OrderList"))
        page.controller.start()
        await waitUntil { page.controller.snapshot.phase == .content }
        let other = try await open("H", on: orders)
        orders.router.path.removeAll()
        let detail = try await open("C", on: orders)
        let owner = detail.owner
        XCTAssertNotNil(owner.loginEpoch)
        XCTAssertEqual(other.owner, owner)
        XCTAssertEqual(page.controller.owner, owner)
        let cache = orders.cache
        let rows = try XCTUnwrap(cache.readList(account: owner.account, loginEpoch: owner.loginEpoch, scope: "self"))
        XCTAssertTrue(rows.data.items.contains { $0.orderId == "C" })
        XCTAssertGreaterThan(rows.data.items.count, 1)
        let kept = try XCTUnwrap(
            cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: "H")
        )
        XCTAssertNotNil(cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: "C"))
        return Loaded(fixture: fixture, page: page, detail: detail, rows: rows, other: kept)
    }

    /// 先挂住传输再设置核身结果。`firstCheckPasses` 为 false 时，响应回来后的第一次核身就读不出身份；
    /// 为 true 时第一次通过，其后的读取全部失败。返回时凭据仍读不出。
    func receiveRevocation(_ loaded: Loaded, firstCheckPasses: Bool) async throws {
        let orders = loaded.fixture.orders
        let store = loaded.fixture.store
        script.on(path, .hold)
        XCTAssertTrue(loaded.detail.refresh())
        await waitUntil("未挂起刷新请求") { WalletStubProtocol.heldIds.count == 1 }
        let request = try XCTUnwrap(WalletStubProtocol.heldIds.first)
        XCTAssertEqual(WalletStubProtocol.requests("GET", "/v1/orders/C").last?.id, request)
        var passed = false
        orders.identityCheckPassed = {
            passed = true
            store.failReads(fromNth: 1)
        }
        defer { orders.identityCheckPassed = nil }
        if !firstCheckPasses {
            store.failReads(fromNth: 1)
        }
        script.fail(path, 30701)
        WalletStubProtocol.release(request, with: .envelope(code: 30701, data: "{}", headers: [:]))
        await waitUntil("30701 没有结算") { loaded.detail.inFlight == 0 && !loaded.detail.snapshot.refreshing }
        XCTAssertEqual(passed, firstCheckPasses, "首次核身的结论与场景不符")
        XCTAssertEqual(loaded.detail.ownerCheck, .unknown)
        XCTAssertFalse(loaded.detail.isLeft)
    }

    /// 用独立的存储实例写入，不触碰旧实例内存里待处理的结果。
    func seedNextLogin(_ loaded: Loaded, account: String) throws -> NextLogin {
        let tokens = loaded.fixture.tokens
        try tokens.save(access: "next", refresh: "next-refresh", scope: "full", account: account)
        let epoch = try XCTUnwrap(tokens.loginEpoch)
        XCTAssertNotEqual(epoch, loaded.owner.loginEpoch)
        let response = try OrderVisualData.change(OrderVisualData.detail("detail_estimated"), ["est_rebate_fen": 635])
        let detail = try XCTUnwrap(OrderJSON.detail(response))
        let list = try XCTUnwrap(OrderJSON.listData(["items": [OrderJSON.encode(detail.summary)]]))
        let time = loaded.rows.fetchedAt + 60_000
        let cache = diskStore(loaded)
        cache.writeDetail(account: account, loginEpoch: epoch, detail: detail, fetchedAt: time)
        cache.writeList(account: account, loginEpoch: epoch, scope: "self", data: list, fetchedAt: time)
        let saved = try XCTUnwrap(cache.readDetail(account: account, loginEpoch: epoch, orderId: "C"))
        let rows = try XCTUnwrap(cache.readList(account: account, loginEpoch: epoch, scope: "self"))
        XCTAssertEqual(saved.detail.summary.estRebateFen, 635)
        XCTAssertEqual(rows.data.items.map(\.orderId), ["C"])
        return NextLogin(account: account, epoch: epoch, detail: saved, rows: rows)
    }

    func diskStore(_ loaded: Loaded) -> OrderCacheStore {
        let store = OrderCacheStore(root: loaded.fixture.orders.cache.root)
        store.partitionedByLoginEpoch = true
        return store
    }

    /// 断网重启：同一份凭据与磁盘目录，新的存储实例与 AppOrders。
    func relaunch(_ loaded: Loaded) throws -> AppOrders {
        for key in [path, "GET /v1/orders", "GET /v1/orders/H"] {
            script.on(key, .disconnect)
        }
        let fixture = loaded.fixture
        let disk = OrderCacheStore(root: fixture.orders.cache.root)
        return try AppOrders(
            network: fixture.network, config: fixture.config, routing: fixture.routing, login: fixture.login,
            cleaner: OrderCacheCleaner(store: disk), defaults: XCTUnwrap(UserDefaults(suiteName: suite)),
            credentialsReadable: { fixture.runner.credentialsReadable }
        )
    }
}

// MARK: - 核对

extension OrderUnconfirmedRevocationTests {
    func cached(_ id: String, in cache: OrderCacheStore, _ loaded: Loaded) -> CachedOrderDetail? {
        cache.readDetail(account: loaded.owner.account, loginEpoch: loaded.owner.loginEpoch, orderId: id)
    }

    func cachedRows(in cache: OrderCacheStore, _ loaded: Loaded) -> CachedOrderList? {
        cache.readList(account: loaded.owner.account, loginEpoch: loaded.owner.loginEpoch, scope: "self")
    }

    func remaining(_ loaded: Loaded) -> [OrderSummary] {
        loaded.rows.data.items.filter { $0.orderId != "C" }
    }

    /// 确认前只看其余订单。这一单此时是否先隐藏，由实现决定。
    func assertOthersKept(in cache: OrderCacheStore, _ loaded: Loaded, line: UInt = #line) {
        XCTAssertEqual(cached("H", in: cache, loaded), loaded.other, line: line)
        let items = cachedRows(in: cache, loaded)?.data.items.filter { $0.orderId != "C" }
        XCTAssertEqual(items, remaining(loaded), line: line)
    }

    func assertHidden(in cache: OrderCacheStore, _ loaded: Loaded, line: UInt = #line) {
        XCTAssertNil(cached("C", in: cache, loaded), "已失效订单的详情不能再读到", line: line)
        let rows = cachedRows(in: cache, loaded)
        XCTAssertEqual(rows?.data.items, remaining(loaded), "列表只少这一单", line: line)
        XCTAssertEqual(rows?.fetchedAt, loaded.rows.fetchedAt, "删除一行不算重新取数", line: line)
        XCTAssertEqual(cached("H", in: cache, loaded), loaded.other, line: line)
    }

    func assertKept(_ next: NextLogin, in cache: OrderCacheStore, line: UInt = #line) {
        XCTAssertEqual(
            cache.readDetail(account: next.account, loginEpoch: next.epoch, orderId: "C"), next.detail, line: line
        )
        XCTAssertEqual(
            cache.readList(account: next.account, loginEpoch: next.epoch, scope: "self"), next.rows, line: line
        )
    }

    /// 先核对磁盘，再走真实页面。
    func assertOffline(_ orders: AppOrders, _ loaded: Loaded) async throws {
        assertHidden(in: orders.cache, loaded)
        let page = orders.listPage(RouteDestination(route: "OrderList"))
        page.controller.start()
        await waitUntil { page.controller.inFlight == 0 && page.controller.snapshot.phase == .stale }
        XCTAssertEqual(page.controller.snapshot.items, remaining(loaded))
        let denied = try await open("C", on: orders)
        XCTAssertEqual(denied.owner, loaded.owner)
        XCTAssertEqual(denied.snapshot.phase, .error)
        XCTAssertNil(denied.snapshot.detail)
        XCTAssertNil(denied.copyTicket())
        let other = try await open("H", on: orders)
        XCTAssertEqual(other.snapshot.phase, .stale)
        XCTAssertEqual(other.snapshot.detail, loaded.other.detail)
    }
}

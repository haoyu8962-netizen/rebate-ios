@testable import Couli
import Foundation
import OrderCore
import Orders
import Router
import XCTest

private let orderKey = "GET /v1/orders/C"

/// G10 / BR-ID-30。首次 30701 到达时身份未知，页面仍在栈。身份恢复后的补取没有拿到结论，不能推翻已收到的 30701。
/// 只有之后真实成功的响应才能让这一单重新可见。
extension OrderUnconfirmedRevocationTests {
    // MARK: - 补取失败

    func testFirstCheckUnknownThenRefetchOfflineKeepsOrderHidden() async throws {
        try await checkFailedRefetch(.disconnect)
    }

    func testFirstCheckUnknownThenRefetch50001KeepsOrderHidden() async throws {
        try await checkFailedRefetch(Self.failure(50001))
    }

    func testFirstCheckUnknownThenRefetch50303KeepsOrderHidden() async throws {
        try await checkFailedRefetch(Self.failure(50303))
    }

    private func checkFailedRefetch(_ reply: WalletStubProtocol.Reply) async throws {
        let loaded = try await load()
        defer { loaded.fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        try await recover(loaded, refetch: reply)
        assertGone(loaded)
        // 用户再次刷新或重试，仍然没有新的结论。
        _ = loaded.detail.refresh() || loaded.detail.retry()
        await settle()
        await waitUntil("再次读取没有结算") { loaded.detail.inFlight == 0 }
        assertGone(loaded)
        // 先核对重启结果，再让旧页出栈，不给它在退出时补写的机会。
        try await assertOffline(relaunch(loaded), loaded)
    }

    // MARK: - 更新的成功响应

    func testFirstCheckUnknownThenSuccessfulRefetchKeepsOrder() async throws {
        let loaded = try await load()
        let orders = loaded.fixture.orders
        defer { loaded.fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        try await recover(loaded, refetch: freshReply())
        assertFresh(loaded.detail)
        XCTAssertEqual(row(loaded.page)?.estRebateFen, 635)
        assertFreshCache(orders.cache, loaded)
        XCTAssertEqual(cachedRows(in: orders.cache, loaded), loaded.rows)

        orders.router.path.removeAll()
        orders.checkSession()
        await settle()
        assertFreshCache(orders.cache, loaded)
        XCTAssertNotNil(row(loaded.page))
        let next = try relaunch(loaded)
        XCTAssertEqual(cachedRows(in: next.cache, loaded), loaded.rows)
        let reopened = try await open("C", on: next)
        XCTAssertEqual(reopened.snapshot.phase, .stale)
        XCTAssertEqual(reopened.snapshot.detail?.summary.estRebateFen, 635)
    }

    func testSuccessAfterFailedRefetchIsNotRemovedAgain() async throws {
        let loaded = try await load()
        let orders = loaded.fixture.orders
        defer { loaded.fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        try await recover(loaded, refetch: .disconnect)
        assertGone(loaded)

        try script.on(orderKey, freshReply())
        let reopened = try await open("C", on: orders)
        assertFresh(reopened)
        XCTAssertTrue(loaded.page.controller.refresh())
        await waitUntil { loaded.page.controller.inFlight == 0 && !loaded.page.controller.snapshot.refreshing }
        XCTAssertNotNil(row(loaded.page), "列表的真实成功响应可以重新带回这一单")
        // 旧页仍在栈里时核对一次，全部出栈后再核对一次。
        orders.checkSession()
        await settle()
        assertFresh(reopened)
        assertFreshCache(orders.cache, loaded)
        orders.router.path.removeAll()
        orders.checkSession()
        await settle()
        assertFreshCache(orders.cache, loaded)
        assertFreshCache(diskStore(loaded), loaded)
        XCTAssertNotNil(row(loaded.page))
    }

    /// 收到 30701 的页面还在，另一详情先取得更新的成功响应，旧页随后补取失败。
    func testFailedRefetchCannotRemoveNewerSuccessFromAnotherDetail() async throws {
        let loaded = try await load()
        let orders = loaded.fixture.orders
        defer { loaded.fixture.store.stopFailing() }
        let newer = try await open("C", on: orders)
        XCTAssertFalse(newer === loaded.detail)
        try await receiveRevocation(loaded, firstCheckPasses: false)
        try await refreshSuccessfully(newer, loaded)
        script.on(orderKey, .disconnect)
        orders.checkSession()
        await settle()
        await waitUntil("旧页没有结算") { loaded.detail.inFlight == 0 }
        try assertNewerKept(newer, loaded)
    }

    /// 收到 30701 的页面已退出，下层同一单先刷新成功，之后才核对会话。
    func testQueuedRevocationCannotRemoveNewerSuccessFromLowerDetail() async throws {
        let loaded = try await load()
        let orders = loaded.fixture.orders
        defer { loaded.fixture.store.stopFailing() }
        let upper = try await open("C", on: orders)
        XCTAssertFalse(upper === loaded.detail)
        let revoked = Loaded(
            fixture: loaded.fixture, page: loaded.page, detail: upper, rows: loaded.rows, other: loaded.other
        )
        try await receiveRevocation(revoked, firstCheckPasses: false)
        orders.router.path.removeLast()
        XCTAssertTrue(upper.isLeft)
        XCTAssertFalse(loaded.detail.isLeft)
        try await refreshSuccessfully(loaded.detail, loaded)
        script.on(orderKey, .disconnect)
        orders.checkSession()
        await settle()
        try assertNewerKept(loaded.detail, loaded)
    }

    // MARK: - 另一身份

    func testOpenPageCannotRefetchOrRemoveForNewLoginOfSameAccount() async throws {
        try await checkNewLoginBeforeRecovery(account: "user-a", reply: .disconnect)
    }

    func testOpenPageCannotRefetchOrRemoveForAnotherAccount() async throws {
        try await checkNewLoginBeforeRecovery(account: "user-b", reply: Self.failure(50001))
    }

    /// 断网会触发一次自动重试。重试前已重新登录，网络层不能再用新登录发出。
    func testLateOfflineRefetchCannotTouchNewLoginOfSameAccount() async throws {
        try await checkNewLoginDuringRefetch(account: "user-a", reply: .disconnect, moment: .beforeRetry)
    }

    func testLateOfflineRefetchCannotTouchAnotherAccount() async throws {
        try await checkNewLoginDuringRefetch(account: "user-b", reply: .disconnect, moment: .beforeRetry)
    }

    /// 重试也已按原身份发出，最终的断网结果在换登录之后才到页面。
    func testLateOfflineRetryCannotTouchNewLoginOfSameAccount() async throws {
        try await checkNewLoginDuringRefetch(account: "user-a", reply: .disconnect, moment: .duringRetry)
    }

    func testLateOfflineRetryCannotTouchAnotherAccount() async throws {
        try await checkNewLoginDuringRefetch(account: "user-b", reply: .disconnect, moment: .duringRetry)
    }

    func testLate50001RefetchCannotTouchAnotherAccount() async throws {
        try await checkNewLoginDuringRefetch(account: "user-b", reply: Self.failure(50001), moment: .duringFirstAttempt)
    }

    private func checkNewLoginBeforeRecovery(account: String, reply: WalletStubProtocol.Reply) async throws {
        let loaded = try await load()
        let fixture = loaded.fixture
        defer { fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        let next = try seedNextLogin(loaded, account: account)
        script.on(orderKey, reply)
        let sent = sentCount
        fixture.store.stopFailing()
        fixture.orders.checkSession()
        await settle()
        XCTAssertEqual(loaded.detail.snapshot.phase, .cleared)
        XCTAssertEqual(sentCount, sent, "旧详情不能用新登录补取")
        assertKept(next, in: fixture.orders.cache)
        assertKept(next, in: diskStore(loaded))
    }

    /// 换登录落在补取的哪一步。
    private enum LoginMoment {
        /// 首次请求在途，应答有统一外壳，不会重试。
        case duringFirstAttempt
        /// 首次请求在途，应答是断网，还有一次自动重试没发。
        case beforeRetry
        /// 自动重试在途，之后不再重试。
        case duringRetry
    }

    /// 补取已按原身份发出，失败响应在换登录之后、会话通知之前到达。
    private func checkNewLoginDuringRefetch(
        account: String, reply: WalletStubProtocol.Reply, moment: LoginMoment
    ) async throws {
        let loaded = try await load()
        let fixture = loaded.fixture
        defer { fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        // 每次尝试都挂起。多发出的请求不会自行结束，会被结算等待和请求数同时发现。
        script.on(orderKey, .hold)
        let sent = sentCount
        fixture.store.stopFailing()
        fixture.orders.checkSession()
        var request = try await heldRefetch(attempt: 1, after: sent)
        if moment == .duringRetry {
            WalletStubProtocol.release(request, with: reply)
            request = try await heldRefetch(attempt: 2, after: sent)
        }
        let attempts = sentCount
        if moment == .beforeRetry {
            // 真实的重新登录会推进网络层的会话世代，只改令牌存储不会。AppOrders 此时仍未收到通知。
            let generation = fixture.network.client.sessionGeneration
            fixture.network.client.signOut()
            XCTAssertNotEqual(fixture.network.client.sessionGeneration, generation)
        }
        let next = try seedNextLogin(loaded, account: account)
        XCTAssertFalse(loaded.detail.isLeft, "前提是会话通知还没到")
        XCTAssertNotEqual(loaded.detail.snapshot.phase, .cleared, "前提是会话通知还没到")
        XCTAssertEqual(loaded.detail.inFlight, 1, "前提是补取仍在途")
        WalletStubProtocol.release(request, with: reply)
        await waitUntil("迟到响应没有结算") { loaded.detail.inFlight == 0 }
        assertNoRefetchForNextLogin(after: sent, attempts: attempts)
        XCTAssertNil(loaded.detail.snapshot.detail, "迟到结果不能带回旧内容")
        XCTAssertNil(loaded.detail.copyTicket())
        assertKept(next, in: fixture.orders.cache)
        assertKept(next, in: diskStore(loaded))
        fixture.orders.checkSession()
        await settle()
        XCTAssertEqual(loaded.detail.snapshot.phase, .cleared)
        assertNoRefetchForNextLogin(after: sent, attempts: attempts)
        assertKept(next, in: fixture.orders.cache)
        assertKept(next, in: diskStore(loaded))
    }
}

// MARK: - 步骤与核对

private extension OrderUnconfirmedRevocationTests {
    static func failure(_ code: Int) -> WalletStubProtocol.Reply {
        .envelope(code: code, data: "{}", headers: [:])
    }

    var sentCount: Int {
        WalletStubProtocol.requests("GET", "/v1/orders/C").count
    }

    /// 等第 `attempt` 次补取挂起。`sent` 是补取开始前的请求数。
    func heldRefetch(attempt: Int, after sent: Int) async throws -> Int {
        await waitUntil("第 \(attempt) 次补取没有挂起") {
            self.sentCount == sent + attempt && WalletStubProtocol.heldIds.count == 1
        }
        let request = try XCTUnwrap(WalletStubProtocol.heldIds.first)
        XCTAssertEqual(WalletStubProtocol.requests("GET", "/v1/orders/C").last?.id, request)
        XCTAssertEqual(sentCount, sent + attempt)
        return request
    }

    /// 换登录之后不再有补取发出，已发出的都带原登录的令牌。
    func assertNoRefetchForNextLogin(after sent: Int, attempts: Int, line: UInt = #line) {
        let refetches = WalletStubProtocol.requests("GET", "/v1/orders/C").dropFirst(sent)
        XCTAssertEqual(sentCount, attempts, "旧详情不能用新登录补取", line: line)
        XCTAssertTrue(WalletStubProtocol.heldIds.isEmpty, "不能留下在途补取", line: line)
        XCTAssertFalse(refetches.isEmpty, line: line)
        for request in refetches {
            XCTAssertEqual(request.header("Authorization"), "Bearer at", line: line)
        }
    }

    func freshReply() throws -> WalletStubProtocol.Reply {
        let fields = try OrderVisualData.change(OrderVisualData.detail("detail_estimated"), ["est_rebate_fen": 635])
        return try .envelope(code: 0, data: body(fields), headers: [:])
    }

    /// 恢复同一身份，等补取真正发出并结算。
    func recover(_ loaded: Loaded, refetch reply: WalletStubProtocol.Reply) async throws {
        script.on(orderKey, reply)
        let sent = sentCount
        loaded.fixture.store.stopFailing()
        loaded.fixture.orders.checkSession()
        await waitUntil("身份恢复后没有补取") { self.sentCount > sent }
        await waitUntil("补取没有结算") { loaded.detail.inFlight == 0 && !loaded.detail.snapshot.refreshing }
        XCTAssertEqual(loaded.detail.ownerCheck, .current)
        XCTAssertFalse(loaded.detail.isLeft)
    }

    /// 身份已可读，但还没有会话核对。这次请求晚于 30701 发出。
    func refreshSuccessfully(_ detail: OrderDetailController, _ loaded: Loaded) async throws {
        try script.on(orderKey, freshReply())
        loaded.fixture.store.stopFailing()
        XCTAssertTrue(detail.refresh())
        await waitUntil("刷新没有结算") { detail.inFlight == 0 && !detail.snapshot.refreshing }
        assertFresh(detail)
        assertFreshCache(loaded.fixture.orders.cache, loaded)
    }

    func row(_ page: OrderListPageConfig) -> OrderSummary? {
        page.controller.snapshot.items.first { $0.orderId == "C" }
    }

    func assertGone(_ loaded: Loaded, line: UInt = #line) {
        let snapshot = loaded.detail.snapshot
        XCTAssertNil(snapshot.detail, "补取没有结论，不能继续展示已失效订单", line: line)
        XCTAssertTrue([.empty, .error].contains(snapshot.phase), "实际为 \(snapshot.phase)", line: line)
        XCTAssertNil(loaded.detail.copyTicket(), line: line)
        XCTAssertEqual(loaded.page.controller.snapshot.items, remaining(loaded), line: line)
        assertHidden(in: loaded.fixture.orders.cache, loaded, line: line)
    }

    func assertFresh(_ detail: OrderDetailController, line: UInt = #line) {
        XCTAssertEqual(detail.snapshot.phase, .content, line: line)
        XCTAssertEqual(detail.snapshot.detail?.summary.estRebateFen, 635, line: line)
        XCTAssertNotNil(detail.copyTicket(), line: line)
    }

    func assertFreshCache(_ cache: OrderCacheStore, _ loaded: Loaded, line: UInt = #line) {
        XCTAssertEqual(
            cached("C", in: cache, loaded)?.detail.summary.estRebateFen, 635, "更新的成功响应被误删", line: line
        )
        XCTAssertEqual(cached("H", in: cache, loaded), loaded.other, line: line)
    }

    func assertNewerKept(_ detail: OrderDetailController, _ loaded: Loaded, line: UInt = #line) throws {
        assertFresh(detail, line: line)
        XCTAssertEqual(row(loaded.page)?.estRebateFen, 635, line: line)
        let next = try relaunch(loaded)
        for cache in [loaded.fixture.orders.cache, next.cache] {
            assertFreshCache(cache, loaded, line: line)
            XCTAssertEqual(cachedRows(in: cache, loaded), loaded.rows, line: line)
        }
    }
}

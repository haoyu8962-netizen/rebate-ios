@testable import Couli
import Foundation
import OrderCore
import Orders
import Router
import XCTest

private let restartOrderKey = "GET /v1/orders/C"
private let restartOtherKey = "GET /v1/orders/H"

/// G10 / BR-ID-30。首次 30701 到达时身份未知，补取还没有结论进程就结束。同一次登录断网重启后，这一单仍不能可见。
/// 补取真实成功后重启，这一单必须保留。旧实例在 `relaunch` 之后不再核对会话、不出栈，相当于已被结束。
extension OrderUnconfirmedRevocationTests {
    // MARK: - 没有补取就结束

    func testFirstCheckUnknownThenExitWithPageOpenHidesOrderOnNextLaunch() async throws {
        let loaded = try await load()
        defer { loaded.fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        XCTAssertFalse(loaded.detail.isLeft)
        try await assertHiddenAfterExit(loaded)
    }

    func testFirstCheckUnknownThenLeavingAndExitHidesOrderOnNextLaunch() async throws {
        let loaded = try await load()
        defer { loaded.fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        loaded.fixture.orders.router.path.removeAll()
        XCTAssertTrue(loaded.detail.isLeft)
        try await assertHiddenAfterExit(loaded)
    }

    /// 第二次启动全程读不出身份，第三次启动后才读出。中间那次启动不能丢掉保护。
    func testFirstCheckUnknownThenExitHidesOrderWhenLaterLaunchReadsIdentityLate() async throws {
        let loaded = try await load()
        defer { loaded.fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        let second = try relaunch(loaded)
        second.checkSession()
        XCTAssertFalse(second.currentOwner().identityKnown, "前提是第二次启动读不出身份")
        let third = try relaunch(loaded)
        XCTAssertFalse(third.currentOwner().identityKnown, "前提是第三次启动时仍读不出身份")
        loaded.fixture.store.stopFailing()
        third.checkSession()
        XCTAssertEqual(third.currentOwner(), loaded.owner)
        try await assertOffline(third, loaded)
        // 首次读取可能已消费保护记录，再启动一次也不能恢复。
        try await assertOffline(relaunch(loaded), loaded)
    }

    /// 身份已恢复，补取已发出但没有应答。
    func testExitWhileRefetchIsInFlightHidesOrderOnNextLaunch() async throws {
        let loaded = try await load()
        defer { loaded.fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        _ = try await holdRecoveryRefetch(loaded)
        try await assertHiddenAfterExit(loaded)
    }

    // MARK: - 另一身份

    func testFirstCheckUnknownThenExitCannotHideOrderFromNewLoginOfSameAccount() async throws {
        try await checkRestartAfterNewLogin(account: "user-a", loginFirst: false)
    }

    func testFirstCheckUnknownThenExitCannotHideOrderFromAnotherAccount() async throws {
        try await checkRestartAfterNewLogin(account: "user-b", loginFirst: false)
    }

    /// 新登录的缓存已落盘，旧登录的 30701 才到。写保护记录时只能用旧详情固定的身份。
    func testLateFirstRevocationCannotHideOrderFromNewLoginOfSameAccountAfterExit() async throws {
        try await checkRestartAfterNewLogin(account: "user-a", loginFirst: true)
    }

    func testLateFirstRevocationCannotHideOrderFromAnotherAccountAfterExit() async throws {
        try await checkRestartAfterNewLogin(account: "user-b", loginFirst: true)
    }

    private func checkRestartAfterNewLogin(account: String, loginFirst: Bool) async throws {
        let loaded = try await load()
        let store = loaded.fixture.store
        defer { store.stopFailing() }
        let next: NextLogin
        if loginFirst {
            script.on(restartOrderKey, .hold)
            let request = try await holdForRestart(loaded.detail, excluding: [])
            next = try seedNextLogin(loaded, account: account)
            store.failReads(fromNth: 1)
            await revoke([(loaded.detail, request)])
        } else {
            try await receiveRevocation(loaded, firstCheckPasses: false)
            next = try seedNextLogin(loaded, account: account)
        }
        store.stopFailing()
        let orders = try relaunch(loaded)
        XCTAssertEqual(orders.currentOwner().account, account)
        XCTAssertEqual(orders.currentOwner().loginEpoch, next.epoch)
        assertKept(next, in: orders.cache)
        let page = orders.listPage(RouteDestination(route: "OrderList"))
        page.controller.start()
        await waitUntil { page.controller.inFlight == 0 && page.controller.snapshot.phase == .stale }
        XCTAssertEqual(page.controller.snapshot.items, next.rows.data.items)
        let detail = try await open("C", on: orders)
        XCTAssertEqual(detail.snapshot.phase, .stale)
        XCTAssertEqual(detail.snapshot.detail, next.detail.detail)
    }

    // MARK: - 同一订单的多个详情

    /// 两页都收到 30701，上层退出、下层还在。
    func testBothPagesRevokedWhileIdentityUnknownThenExitHidesOrder() async throws {
        let pair = try await holdPair()
        defer { pair.loaded.fixture.store.stopFailing() }
        pair.loaded.fixture.store.failReads(fromNth: 1)
        await revoke([(pair.loaded.detail, pair.first), (pair.upper, pair.second)])
        XCTAssertEqual(pair.loaded.detail.ownerCheck, .unknown)
        pair.loaded.fixture.orders.router.path.removeLast()
        XCTAssertTrue(pair.upper.isLeft)
        XCTAssertFalse(pair.loaded.detail.isLeft)
        try await assertHiddenAfterExit(pair.loaded)
    }

    func testEarlierSuccessWhileIdentityUnknownThenExitHidesOrder() async throws {
        try await checkEarlierSuccessBeforeExit(identityReadable: false)
    }

    /// 迟到的成功能通过自己的核身，但请求早于 30701，不能撤掉保护。
    func testEarlierSuccessAfterIdentityReadableThenExitHidesOrder() async throws {
        try await checkEarlierSuccessBeforeExit(identityReadable: true)
    }

    private func checkEarlierSuccessBeforeExit(identityReadable: Bool) async throws {
        let pair = try await holdPair()
        let store = pair.loaded.fixture.store
        defer { store.stopFailing() }
        store.failReads(fromNth: 1)
        await revoke([(pair.upper, pair.second)])
        XCTAssertEqual(pair.loaded.detail.inFlight, 1, "前提是较早的请求仍在途")
        if identityReadable {
            store.stopFailing()
        }
        try WalletStubProtocol.release(pair.first, with: restartReply(fen: 412))
        await waitUntil("迟到的成功没有结算") {
            pair.loaded.detail.inFlight == 0 && !pair.loaded.detail.snapshot.refreshing
        }
        XCTAssertEqual(pair.loaded.detail.ownerCheck, identityReadable ? .current : .unknown)
        try await assertHiddenAfterExit(pair.loaded)
    }

    /// 30701 之后发出的请求在另一页成功，会话核对还没来进程就结束。
    func testNewerSuccessFromAnotherDetailThenExitKeepsOrder() async throws {
        let loaded = try await load()
        defer { loaded.fixture.store.stopFailing() }
        let newer = try await open("C", on: loaded.fixture.orders)
        XCTAssertFalse(newer === loaded.detail)
        try await receiveRevocation(loaded, firstCheckPasses: false)
        try script.on(restartOrderKey, restartReply(fen: 635))
        loaded.fixture.store.stopFailing()
        XCTAssertTrue(newer.refresh())
        await waitUntil("刷新没有结算") { newer.inFlight == 0 && !newer.snapshot.refreshing }
        XCTAssertEqual(newer.snapshot.detail?.summary.estRebateFen, 635)
        // 连续两次启动：残留的保护记录不能在之后某次读取时误删。
        for _ in 0..<2 {
            let next = try relaunch(loaded)
            XCTAssertEqual(cachedRows(in: next.cache, loaded), loaded.rows)
            try await assertFreshOffline(next, loaded)
        }
    }

    // MARK: - 结论先后变化

    /// 成功撤掉第一次的保护，之后又收到 30701，要重新写入保护。
    func testRevocationAfterSuccessfulRefetchIsProtectedAgainOnExit() async throws {
        let loaded = try await load()
        defer { loaded.fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        let request = try await holdRecoveryRefetch(loaded)
        try WalletStubProtocol.release(request, with: restartReply(fen: 635))
        await waitUntil("补取没有成功") {
            loaded.detail.inFlight == 0 && loaded.detail.snapshot.phase == .content
        }
        XCTAssertEqual(cached("C", in: loaded.fixture.orders.cache, loaded)?.detail.summary.estRebateFen, 635)
        try await receiveRevocation(loaded, firstCheckPasses: false)
        try await assertHiddenAfterExit(loaded)
    }

    /// 首次未知，补取再答 30701 并通过首次核身，发布前身份又读不出。清理第一次的记录不能连带丢掉这一次的。
    func testRefetchRevokedThenSecondCheckUnknownThenExitHidesOrder() async throws {
        let loaded = try await load()
        let orders = loaded.fixture.orders
        let store = loaded.fixture.store
        defer { store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        let request = try await holdRecoveryRefetch(loaded)
        var passed = false
        orders.identityCheckPassed = {
            passed = true
            store.failReads(fromNth: 1)
        }
        defer { orders.identityCheckPassed = nil }
        await revoke([(loaded.detail, request)])
        XCTAssertTrue(passed, "前提是补取结果通过了首次核身")
        XCTAssertEqual(loaded.detail.ownerCheck, .unknown, "前提是发布前身份又读不出")
        orders.identityCheckPassed = nil
        try await assertHiddenAfterExit(loaded)
    }

    /// 重启后先隐藏，联网取得真实成功，再断网重启。保护不能变成永久隐藏。
    func testSuccessAfterRelaunchKeepsOrderOnLaterLaunch() async throws {
        let loaded = try await load()
        defer { loaded.fixture.store.stopFailing() }
        try await receiveRevocation(loaded, firstCheckPasses: false)
        loaded.fixture.store.stopFailing()
        let second = try relaunch(loaded)
        assertHidden(in: second.cache, loaded)
        try script.on(restartOrderKey, restartReply(fen: 635))
        let online = try await open("C", on: second)
        XCTAssertEqual(online.snapshot.phase, .content)
        XCTAssertEqual(online.snapshot.detail?.summary.estRebateFen, 635)
        try await assertFreshOffline(relaunch(loaded), loaded)
    }

    /// 同一登录的两单都在身份未知时失效。C 补取成功，H 的补取还没应答就结束：只保留 C，H 仍隐藏。
    func testSuccessfulRefetchOfOneOrderKeepsAnotherOrderProtectedOnExit() async throws {
        let loaded = try await load()
        let orders = loaded.fixture.orders
        let store = loaded.fixture.store
        defer { store.stopFailing() }
        let other = try await open("H", on: orders)
        script.on(restartOrderKey, .hold)
        script.on(restartOtherKey, .hold)
        let first = try await holdForRestart(loaded.detail, excluding: [])
        let second = try await holdForRestart(other, excluding: [first])
        store.failReads(fromNth: 1)
        await revoke([(loaded.detail, first), (other, second)])

        try script.on(restartOrderKey, restartReply(fen: 635))
        store.stopFailing()
        orders.checkSession()
        await waitUntil("C 没有补取成功，或 H 的补取没有挂起") {
            loaded.detail.inFlight == 0 && loaded.detail.snapshot.phase == .content
                && other.inFlight == 1 && WalletStubProtocol.heldIds.count == 1
        }

        let next = try relaunch(loaded)
        XCTAssertEqual(cached("C", in: next.cache, loaded)?.detail.summary.estRebateFen, 635)
        XCTAssertNil(cached("H", in: next.cache, loaded), "另一单没有结论，不能随 C 一起恢复")
        XCTAssertEqual(
            cachedRows(in: next.cache, loaded)?.data.items, loaded.rows.data.items.filter { $0.orderId != "H" }
        )
        let kept = try await open("C", on: next)
        XCTAssertEqual(kept.snapshot.phase, .stale)
        XCTAssertEqual(kept.snapshot.detail?.summary.estRebateFen, 635)
        let denied = try await open("H", on: next)
        XCTAssertEqual(denied.snapshot.phase, .error)
        XCTAssertNil(denied.snapshot.detail)
        XCTAssertNil(denied.copyTicket())
    }
}

// MARK: - 步骤与核对

/// 同一订单的两个详情，刷新都在途。`first` 属于下层 `loaded.detail`，先发出；`second` 属于 `upper`。
private struct RestartPair {
    let loaded: OrderUnconfirmedRevocationTests.Loaded
    let upper: OrderDetailController
    let first: Int
    let second: Int
}

private extension OrderUnconfirmedRevocationTests {
    func restartReply(fen: Int) throws -> WalletStubProtocol.Reply {
        let fields = try OrderVisualData.change(OrderVisualData.detail("detail_estimated"), ["est_rebate_fen": fen])
        return try .envelope(code: 0, data: body(fields), headers: [:])
    }

    /// 发起一次刷新并等它挂起。调用前先把对应路径登记为 `.hold`。
    func holdForRestart(_ detail: OrderDetailController, excluding known: [Int]) async throws -> Int {
        XCTAssertTrue(detail.refresh())
        await waitUntil("未挂起刷新请求") { WalletStubProtocol.heldIds.count == known.count + 1 }
        return try XCTUnwrap(WalletStubProtocol.heldIds.first { !known.contains($0) })
    }

    func holdPair() async throws -> RestartPair {
        let loaded = try await load()
        let upper = try await open("C", on: loaded.fixture.orders)
        XCTAssertFalse(upper === loaded.detail)
        script.on(restartOrderKey, .hold)
        let first = try await holdForRestart(loaded.detail, excluding: [])
        let second = try await holdForRestart(upper, excluding: [first])
        return RestartPair(loaded: loaded, upper: upper, first: first, second: second)
    }

    /// 依次放行 30701，每个都等到结算。
    func revoke(_ requests: [(OrderDetailController, Int)]) async {
        for (detail, request) in requests {
            WalletStubProtocol.release(request, with: .envelope(code: 30701, data: "{}", headers: [:]))
            await waitUntil("30701 没有结算") { detail.inFlight == 0 && !detail.snapshot.refreshing }
        }
    }

    /// 恢复同一身份并核对会话，让补取挂起，返回它的请求号。
    func holdRecoveryRefetch(_ loaded: Loaded) async throws -> Int {
        script.on(restartOrderKey, .hold)
        loaded.fixture.store.stopFailing()
        loaded.fixture.orders.checkSession()
        await waitUntil("补取没有挂起") {
            loaded.detail.inFlight == 1 && WalletStubProtocol.heldIds.count == 1
        }
        return try XCTUnwrap(WalletStubProtocol.heldIds.first)
    }

    /// 凭据恢复可读，但旧实例没有得到任何通知就结束。新实例断网启动。
    func assertHiddenAfterExit(_ loaded: Loaded) async throws {
        loaded.fixture.store.stopFailing()
        let next = try relaunch(loaded)
        XCTAssertEqual(next.currentOwner(), loaded.owner)
        try await assertOffline(next, loaded)
    }

    func assertFreshOffline(_ orders: AppOrders, _ loaded: Loaded) async throws {
        XCTAssertEqual(
            cached("C", in: orders.cache, loaded)?.detail.summary.estRebateFen, 635, "更新的成功响应被误删"
        )
        XCTAssertEqual(cached("H", in: orders.cache, loaded), loaded.other)
        let detail = try await open("C", on: orders)
        XCTAssertEqual(detail.owner, loaded.owner)
        XCTAssertEqual(detail.snapshot.phase, .stale)
        XCTAssertEqual(detail.snapshot.detail?.summary.estRebateFen, 635)
        XCTAssertNotNil(detail.copyTicket())
    }
}

@testable import Couli
import Foundation
import OrderCore
import Orders
import Router
import XCTest

private let lateOrderKey = "GET /v1/orders/C"

/// G10 / BR-ID-30。同一登录有两个同单详情页，B 的请求先发出，A 的请求后发出并先收到 30701，当时身份读不出。
/// B 的成功响应到得再晚，也是更早的请求，不能抵消 30701。30701 之后发出的请求成功，才以新结果为准。
extension OrderUnconfirmedRevocationTests {
    // MARK: - 较早请求的迟到成功

    func testEarlierRequestSucceedingWhileIdentityUnknownCannotCancelRevocation() async throws {
        let overlap = try await overlap()
        try await deliverEarlierSuccess(overlap)
        XCTAssertEqual(overlap.revoked.ownerCheck, .unknown, "前提是成功到达时身份仍读不出")
        try await recoverIdentity(overlap, reply: .disconnect, refetches: true)
        try await assertStaysGone(overlap)
    }

    /// 身份已可读，会话核对还没到。此时 B 的迟到成功能通过自己的核身。
    func testEarlierRequestSucceedingBeforeSessionCheckCannotCancelRevocation() async throws {
        let overlap = try await overlap()
        overlap.loaded.fixture.store.stopFailing()
        try await deliverEarlierSuccess(overlap)
        XCTAssertEqual(overlap.revoked.ownerCheck, .current)
        // 实现可以在这时就确认移除，不要求 A 一定再补取。
        try await recoverIdentity(overlap, reply: .disconnect, refetches: false)
        try await assertStaysGone(overlap)
    }

    /// 收到 30701 的是上层页，已经退出。下层页的迟到成功同样不能抵消排队中的移除。
    func testEarlierRequestSucceedingAfterRevokedPageLeftCannotCancelRevocation() async throws {
        let overlap = try await overlap(revokedOnTop: true)
        overlap.loaded.fixture.orders.router.path.removeLast()
        XCTAssertTrue(overlap.revoked.isLeft)
        XCTAssertFalse(overlap.earlier.isLeft)
        try await deliverEarlierSuccess(overlap)
        try await recoverIdentity(overlap, reply: .disconnect, refetches: false)
        try await assertStaysGone(overlap)
    }

    // MARK: - 30701 之后发出的请求

    /// 忽略迟到成功不能变成永久隐藏。恢复后的补取晚于 30701 发出，成功即以它为准。
    func testRefetchSentAfterRevocationStillWinsOverEarlierSuccess() async throws {
        let overlap = try await overlap()
        let loaded = overlap.loaded
        try await deliverEarlierSuccess(overlap)
        try await recoverIdentity(overlap, reply: lateReply(fen: 635), refetches: true)
        XCTAssertEqual(overlap.revoked.snapshot.phase, .content)
        XCTAssertEqual(overlap.revoked.snapshot.detail?.summary.estRebateFen, 635)
        XCTAssertNotNil(overlap.revoked.copyTicket())
        XCTAssertNotEqual(overlap.earlier.snapshot.detail?.summary.estRebateFen, 412, "不能停在较早的响应")
        XCTAssertEqual(
            loaded.page.controller.snapshot.items.first { $0.orderId == "C" }?.estRebateFen, 635
        )
        let next = try relaunch(loaded)
        for cache in [loaded.fixture.orders.cache, next.cache] {
            XCTAssertEqual(cached("C", in: cache, loaded)?.detail.summary.estRebateFen, 635)
            XCTAssertEqual(cachedRows(in: cache, loaded), loaded.rows)
        }
    }

    // MARK: - 另一身份

    func testEarlierSuccessCannotTouchNewLoginOfSameAccount() async throws {
        try await checkEarlierSuccessAfterNewLogin(account: "user-a")
    }

    func testEarlierSuccessCannotTouchAnotherAccount() async throws {
        try await checkEarlierSuccessAfterNewLogin(account: "user-b")
    }

    private func checkEarlierSuccessAfterNewLogin(account: String) async throws {
        let overlap = try await overlap()
        let loaded = overlap.loaded
        let orders = loaded.fixture.orders
        let next = try seedNextLogin(loaded, account: account)
        loaded.fixture.store.stopFailing()
        let sent = lateSentCount
        try await deliverEarlierSuccess(overlap)
        assertKept(next, in: orders.cache)
        assertKept(next, in: diskStore(loaded))
        assertNothingCopied(overlap)
        orders.checkSession()
        await settle()
        for detail in [overlap.revoked, overlap.earlier] {
            XCTAssertEqual(detail.snapshot.phase, .cleared)
            XCTAssertNil(detail.snapshot.detail)
        }
        XCTAssertEqual(lateSentCount, sent, "旧详情不能用新登录补取")
        assertKept(next, in: orders.cache)
        assertKept(next, in: diskStore(loaded))
        assertNothingCopied(overlap)
    }
}

// MARK: - 步骤与核对

private final class CopyLog {
    var texts: [String] = []
}

private struct Overlap {
    let loaded: OrderUnconfirmedRevocationTests.Loaded
    /// A，后发出、先收到 30701。
    let revoked: OrderDetailController
    /// B，先发出、仍在途。
    let earlier: OrderDetailController
    let request: Int
    let tickets: [OrderDetailCopyTicket]
    let copies: CopyLog
}

private extension OrderUnconfirmedRevocationTests {
    var lateSentCount: Int {
        WalletStubProtocol.requests("GET", "/v1/orders/C").count
    }

    func lateReply(fen: Int) throws -> WalletStubProtocol.Reply {
        let fields = try OrderVisualData.change(OrderVisualData.detail("detail_estimated"), ["est_rebate_fen": fen])
        return try .envelope(code: 0, data: body(fields), headers: [:])
    }

    /// 先后挂起 B、A 的刷新，再让 A 收到 30701。返回时身份读不出，B 仍在途。
    func overlap(revokedOnTop: Bool = false) async throws -> Overlap {
        let loaded = try await load()
        let store = loaded.fixture.store
        addTeardownBlock { @MainActor in store.stopFailing() }
        let upper = try await open("C", on: loaded.fixture.orders)
        XCTAssertFalse(upper === loaded.detail)
        let revoked = revokedOnTop ? upper : loaded.detail
        let earlier = revokedOnTop ? loaded.detail : upper
        XCTAssertEqual(revoked.owner, earlier.owner)
        let copies = CopyLog()
        var tickets: [OrderDetailCopyTicket] = []
        for detail in [revoked, earlier] {
            detail.copy = { text in
                copies.texts.append(text)
                return true
            }
            try tickets.append(XCTUnwrap(detail.copyTicket(), "前提是两页都能复制单号"))
        }

        script.on(lateOrderKey, .hold)
        let first = try await holdRefresh(earlier, excluding: [])
        let second = try await holdRefresh(revoked, excluding: [first])
        XCTAssertEqual(
            WalletStubProtocol.requests("GET", "/v1/orders/C").suffix(2).map(\.id), [first, second],
            "前提是 B 的请求先发出"
        )
        store.failReads(fromNth: 1)
        WalletStubProtocol.release(second, with: .envelope(code: 30701, data: "{}", headers: [:]))
        await waitUntil("30701 没有结算") { revoked.inFlight == 0 && !revoked.snapshot.refreshing }
        XCTAssertEqual(revoked.ownerCheck, .unknown)
        XCTAssertEqual(earlier.inFlight, 1, "前提是 B 仍在途")
        return Overlap(
            loaded: loaded, revoked: revoked, earlier: earlier, request: first, tickets: tickets, copies: copies
        )
    }

    func holdRefresh(_ detail: OrderDetailController, excluding known: [Int]) async throws -> Int {
        XCTAssertTrue(detail.refresh())
        await waitUntil("未挂起刷新请求") { WalletStubProtocol.heldIds.count == known.count + 1 }
        return try XCTUnwrap(WalletStubProtocol.heldIds.first { !known.contains($0) })
    }

    /// 金额与原单、补取都不同，便于看出是哪一次响应。
    func deliverEarlierSuccess(_ overlap: Overlap) async throws {
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(overlap.request))
        try WalletStubProtocol.release(overlap.request, with: lateReply(fen: 412))
        await waitUntil("迟到的成功没有结算") {
            overlap.earlier.inFlight == 0 && !overlap.earlier.snapshot.refreshing
        }
    }

    /// 恢复同一身份并核对会话。断网时每页会自动重试一次，等两页都真正结算。
    func recoverIdentity(_ overlap: Overlap, reply: WalletStubProtocol.Reply, refetches: Bool) async throws {
        script.on(lateOrderKey, reply)
        let sent = lateSentCount
        overlap.loaded.fixture.store.stopFailing()
        overlap.loaded.fixture.orders.checkSession()
        if refetches {
            await waitUntil("身份恢复后没有补取") { self.lateSentCount > sent }
        }
        await settleBoth(overlap)
        XCTAssertEqual(overlap.earlier.ownerCheck, .current)
    }

    func settleBoth(_ overlap: Overlap) async {
        await settle()
        await waitUntil("补取没有结算") {
            [overlap.revoked, overlap.earlier].allSatisfy { $0.inFlight == 0 && !$0.snapshot.refreshing }
        }
    }

    func assertStaysGone(_ overlap: Overlap) async throws {
        assertGoneOnBoth(overlap)
        // 用户再次刷新或重试，仍然断网。
        for detail in [overlap.revoked, overlap.earlier] {
            _ = detail.refresh() || detail.retry()
        }
        await settleBoth(overlap)
        assertGoneOnBoth(overlap)
        try await assertOffline(relaunch(overlap.loaded), overlap.loaded)
    }

    func assertGoneOnBoth(_ overlap: Overlap, line: UInt = #line) {
        for (name, detail) in [("A", overlap.revoked), ("B", overlap.earlier)] {
            XCTAssertNil(detail.copyTicket(), "\(name) 不能再复制", line: line)
            guard !detail.isLeft else { continue }
            XCTAssertNil(detail.snapshot.detail, "\(name) 不能再显示已失效订单", line: line)
            XCTAssertTrue(
                [.empty, .error].contains(detail.snapshot.phase), "\(name) 实际为 \(detail.snapshot.phase)", line: line
            )
        }
        assertNothingCopied(overlap, line: line)
        XCTAssertEqual(overlap.loaded.page.controller.snapshot.items, remaining(overlap.loaded), line: line)
        assertHidden(in: overlap.loaded.fixture.orders.cache, overlap.loaded, line: line)
    }

    /// 失效前已渲染的复制按钮也不能再写剪贴板。
    func assertNothingCopied(_ overlap: Overlap, line: UInt = #line) {
        for (detail, ticket) in zip([overlap.revoked, overlap.earlier], overlap.tickets) {
            detail.copyOrderNo(ticket, rendered: ticket.orderNo)
        }
        XCTAssertEqual(overlap.copies.texts, [], "旧的复制票据仍然有效", line: line)
    }
}

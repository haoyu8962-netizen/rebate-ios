@testable import Couli
import Foundation
import OrderCore
import Orders
import Router
import Session
import XCTest

/// 生产缓存只接受当前分区。先挂住旧请求，再在会话通知之前换登录，验证迟到的 30701 没有写入、清理或复制权限。
@MainActor
final class OrderFundsIdentityTests: XCTestCase {
    private let suite = "OrderFundsIdentityTests." + UUID().uuidString
    private let path = "GET /v1/orders/C"
    private let script = WalletScript()

    override func setUpWithError() throws {
        WalletStubProtocol.reset()
        script.install()
    }

    override func tearDown() {
        WalletStubProtocol.reset()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
    }

    private func body(_ fields: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: fields)
        return try XCTUnwrap(String(bytes: data, encoding: .utf8))
    }

    private func holdRefresh() async throws -> (OrdersAppFixture, OrderDetailController) {
        let fixture = try OrdersAppFixture.make(
            suiteName: suite, defaults: XCTUnwrap(UserDefaults(suiteName: suite)),
            configuration: WalletStubProtocol.configuration()
        )
        script.ok("GET /v1/orders", try body(OrderVisualData.page("history")))
        script.ok(path, try body(OrderVisualData.detail("detail_estimated")))
        let list = fixture.orders.listPage(RouteDestination(route: "OrderList"))
        list.controller.start()
        await waitUntil { list.controller.snapshot.phase == .content }
        list.onOpenDetail("C")
        let destination = try XCTUnwrap(fixture.routing.router.path.last)
        let detail = fixture.orders.detailPage(destination).controller
        detail.start()
        await waitUntil { detail.snapshot.phase == .content }
        XCTAssertEqual(detail.owner, list.controller.owner)
        XCTAssertNotNil(detail.owner.loginEpoch)
        XCTAssertNotNil(detail.copyTicket())
        script.on(path, .hold)
        XCTAssertTrue(detail.refresh())
        await waitUntil("未挂起刷新请求") { WalletStubProtocol.heldIds.count == 1 }
        let request = try XCTUnwrap(WalletStubProtocol.heldIds.first)
        XCTAssertEqual(WalletStubProtocol.requests("GET", "/v1/orders/C").last?.id, request)
        return (fixture, detail)
    }

    private func release(for detail: OrderDetailController) async throws {
        let request = try XCTUnwrap(WalletStubProtocol.heldIds.first)
        WalletStubProtocol.release(request, with: .envelope(code: 30701, data: "{}", headers: [:]))
        await waitUntil("迟到响应没有结算") { detail.inFlight == 0 }
    }

    func testPriorLogin30701CannotDeleteSameOrderFromNewLoginOfSameAccount() async throws {
        try await checkLateResponse(account: "user-a")
    }

    func testPriorAccount30701CannotDeleteSameOrderFromDifferentAccount() async throws {
        try await checkLateResponse(account: "user-b")
    }

    /// 新登录已经独立读到相同 ID 的订单。使用另一份应答，避免把旧身份的缓存作为新身份的输入。
    private func seedNewLogin(_ cache: OrderCacheStore, account: String, epoch: String, at time: Int64) throws {
        let response = try OrderVisualData.change(OrderVisualData.detail("detail_estimated"), [
            "title": "新登录样例", "est_rebate_fen": 635,
        ])
        let detail = try XCTUnwrap(OrderJSON.detail(response))
        let list = try XCTUnwrap(OrderJSON.listData(["items": [OrderJSON.encode(detail.summary)]]))
        cache.writeDetail(account: account, loginEpoch: epoch, detail: detail, fetchedAt: time)
        cache.writeList(account: account, loginEpoch: epoch, scope: "self", data: list, fetchedAt: time)
    }

    private func checkLateResponse(account: String) async throws {
        let (fixture, old) = try await holdRefresh()
        let previous = old.owner
        let ticket = try XCTUnwrap(old.copyTicket())
        let cache = fixture.orders.cache
        let cached = try XCTUnwrap(cache.readDetail(account: previous.account, loginEpoch: previous.loginEpoch,
                                                    orderId: "C"))
        XCTAssertNotNil(cache.readList(account: previous.account, loginEpoch: previous.loginEpoch, scope: "self"))
        try fixture.tokens.save(
            access: "fixture-next",
            refresh: "fixture-next-refresh",
            scope: "full",
            account: account
        )
        let epoch = try XCTUnwrap(fixture.tokens.loginEpoch)
        XCTAssertNotEqual(epoch, previous.loginEpoch)
        XCTAssertFalse(old.ownerCurrent)
        XCTAssertFalse(old.isLeft, "前提是会话通知还没到，旧页仍然在栈")
        let timestamp = cached.fetchedAt + 60_000
        try seedNewLogin(cache, account: account, epoch: epoch, at: timestamp)
        let saved = try XCTUnwrap(cache.readDetail(account: account, loginEpoch: epoch, orderId: "C"))
        let page = try XCTUnwrap(cache.readList(account: account, loginEpoch: epoch, scope: "self"))
        XCTAssertEqual(saved.detail.summary.estRebateFen, 635)
        XCTAssertEqual(page.data.items.map(\.orderId), ["C"])
        XCTAssertEqual(saved.fetchedAt, timestamp)
        XCTAssertEqual(page.fetchedAt, timestamp)

        try await release(for: old)
        var writes: [String] = []
        old.copy = { writes.append($0); return true }
        old.copyOrderNo(ticket, rendered: ticket.orderNo)
        XCTAssertTrue(writes.isEmpty)
        XCTAssertNil(old.copyTicket())
        XCTAssertFalse(old.refresh())
        XCTAssertEqual(cache.readDetail(account: account, loginEpoch: epoch, orderId: "C"), saved)
        XCTAssertEqual(cache.readList(account: account, loginEpoch: epoch, scope: "self"), page)
        fixture.orders.checkSession()
        XCTAssertEqual(old.snapshot.phase, .cleared)
        XCTAssertNil(old.snapshot.detail)
        XCTAssertEqual(cache.readDetail(account: account, loginEpoch: epoch, orderId: "C"), saved)
        XCTAssertEqual(cache.readList(account: account, loginEpoch: epoch, scope: "self"), page)
    }

    func testUnconfirmedIdentityDefersRevocationUntilConfirmedRefetchAlsoReturns30701() async throws {
        let (fixture, detail) = try await holdRefresh()
        let owner = detail.owner
        let cache = fixture.orders.cache
        let previous = try XCTUnwrap(cache.readDetail(
            account: owner.account,
            loginEpoch: owner.loginEpoch,
            orderId: "C"
        ))
        let list = try XCTUnwrap(cache.readList(account: owner.account, loginEpoch: owner.loginEpoch, scope: "self"))
        fixture.store.failReads(fromNth: 1)
        try await release(for: detail)
        XCTAssertTrue(detail.deferral.isPending)
        XCTAssertFalse(detail.snapshot.refreshing)
        XCTAssertNil(detail.copyTicket())
        XCTAssertEqual(cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: "C"), previous)
        XCTAssertEqual(cache.readList(account: owner.account, loginEpoch: owner.loginEpoch, scope: "self"), list)

        script.fail(path, 30701)
        fixture.store.stopFailing()
        fixture.orders.checkSession()
        await waitUntil("身份确认后未补取详情") { detail.inFlight == 0 && detail.snapshot.phase == .empty }
        XCTAssertEqual(WalletStubProtocol.requests("GET", "/v1/orders/C").count, 3)
        XCTAssertNil(cache.readDetail(account: owner.account, loginEpoch: owner.loginEpoch, orderId: "C"))
        let kept = try XCTUnwrap(cache.readList(account: owner.account, loginEpoch: owner.loginEpoch, scope: "self"))
        XCTAssertEqual(kept.data.items, list.data.items.filter { $0.orderId != "C" })
        XCTAssertEqual(kept.fetchedAt, list.fetchedAt)
    }
}

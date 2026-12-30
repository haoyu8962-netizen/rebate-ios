import ClientCore
import Combine
@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import OrderCore
import Orders
import Router
import Session
import SwiftUI
import UIKit
import XCTest

/// 只给换代用例卸载路由，保留 AppOrders、原执行器和已结算的响应。
@MainActor
private final class DeferredLimitMount: ObservableObject {
    @Published var mounted = true
    var displayed = false
}

@MainActor
private struct DeferredLimitRoot: View {
    @ObservedObject var host: DeferredLimitMount
    let destination: RouteDestination

    var body: some View {
        if host.mounted {
            OrderListRouteView(destination: destination)
                .onAppear { host.displayed = true }
                .onDisappear { host.displayed = false }
        }
    }
}

/// APP-08：金额重取的 42901 在身份尚不可读时已经返回。全部响应由 WalletStubProtocol 在本机提供。
@MainActor
final class OrderDeferredLimitTests: OrderAmountRetryCase {
    @MainActor
    private struct Interrupted {
        let order: RetryOrder
        let list: OrderListController
        let detail: OrderDetailController?
        let tap: Attempt
        let earliest: Int64
        let latest: Int64
    }

    func testListLimitStillBindsAllEntriesWhenTheSameIdentityReturns() async throws {
        try await restore(detail: false)
    }

    func testDetailLimitStillBindsAllEntriesWhenTheSameIdentityReturns() async throws {
        try await restore(detail: true)
    }

    func testListLimitCannotFollowTheSameOrderIDToAnotherAccount() async throws {
        try await replaceIdentity(detail: false, account: "user-b")
    }

    func testDetailLimitCannotFollowTheSameOrderIDToAnotherAccount() async throws {
        try await replaceIdentity(detail: true, account: "user-b")
    }

    func testListLimitCannotFollowTheSameAccountToANewLoginEpoch() async throws {
        try await replaceIdentity(detail: false, account: "user-a")
    }

    func testDetailLimitCannotFollowTheSameAccountToANewLoginEpoch() async throws {
        try await replaceIdentity(detail: true, account: "user-a")
    }

    func testListLimitAlreadyElapsedBeforeConfirmationDoesNotStartOver() async throws {
        try await restoreAfterExpiry(detail: false)
    }

    func testDetailLimitAlreadyElapsedBeforeConfirmationDoesNotStartOver() async throws {
        try await restoreAfterExpiry(detail: true)
    }

    /// 用分页契约里的真实游标和足够多的本机样例，使禁用前的翻页确实可用。
    private func pagedList(_ order: RetryOrder, host: DeferredLimitMount?) async throws -> OrderListController {
        let data = try Data(order.listJSON().utf8)
        var page = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rows = OrderVisualData.items(page)
        let neighbor = try XCTUnwrap(rows.last)
        for index in 10...26 {
            rows.append(OrderVisualData.change(neighbor, [
                "order_id": "LOCAL_\(index)", "order_no": "3056789012\(index)",
            ]))
        }
        page["items"] = rows
        page["next_cursor"] = "local-next-page"
        script.ok("GET /v1/orders", try RetryOrder.json(page))
        let destination = RouteDestination(route: "OrderList")
        let config = fixture.orders.listPage(destination)
        config.copy = { _ in XCTFail("金额重试不应复制"); return false }
        fixture.orders.mask.set(false)
        if let host {
            mount(DeferredLimitRoot(host: host, destination: destination))
        } else {
            mount(OrderListRouteView(destination: destination))
        }
        await waitForCard(order)
        XCTAssertEqual(config.controller.snapshot.items.count, rows.count)
        XCTAssertEqual(config.controller.snapshot.nextCursor, "local-next-page")
        XCTAssertTrue(config.controller.snapshot.canLoadMore)
        return config.controller
    }

    private var millis: Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private func interrupt(detail: Bool, seconds: Int64 = 60,
                           host: DeferredLimitMount? = nil) async throws -> Interrupted {
        let order = try RetryOrder()
        let list = try await pagedList(order, host: host)
        let current: OrderDetailController? = if detail {
            try await mountDetail(order)
        } else {
            nil
        }
        let tap = try await begin(order, detail: detail)
        XCTAssertEqual(list.ownerCheck, .current)
        XCTAssertTrue(list.gate.sendAllowed())
        XCTAssertTrue(list.snapshot.canLoadMore)
        XCTAssertEqual(list.inFlight + (current?.inFlight ?? 0), 1)
        let store = fixture.store
        let reads = store.reads
        store.failReads(fromNth: 1)
        // 闸门有自己的实时时钟。用原回包的放行和完成夹住截止时间，避免把恢复时刻当作起点。
        let earliest = millis + seconds * 1000
        finish(tap, with: .envelope(code: 42901, data: "{}", headers: ["Retry-After": String(seconds)]))
        await waitUntil("金额请求必须在凭据读取故障期间结算") {
            store.reads > reads && list.inFlight == 0 && (current?.inFlight ?? 0) == 0
        }
        let latest = millis + seconds * 1000
        fixture.orders.checkSession()
        XCTAssertEqual(list.ownerCheck, .unknown)
        if let current {
            XCTAssertEqual(current.ownerCheck, .unknown)
        }
        assertSingle(tap, order: order)
        return Interrupted(order: order, list: list, detail: current, tap: tap, earliest: earliest, latest: latest)
    }

    private func restore(detail: Bool) async throws {
        defer { fixture.store.stopFailing() }
        let read = try await interrupt(detail: detail)
        let pending = try XCTUnwrap(fixture.orders.listConfig?.pendingTrack)
        XCTAssertEqual(pending.owner, read.list.owner)
        // 同一次身份确认也会恢复待跟单拉取，必须在任何入口实际发包之前落实订单限流。
        pending.refresh()
        await quietWindow()
        assertSingle(read.tap, order: read.order)
        fixture.store.stopFailing()
        fixture.orders.checkSession()
        fixture.orders.checkSession()
        await canvas.pump()
        assertSingle(read.tap, order: read.order)
        XCTAssertTrue(fixture.orders.listConfig?.controller === read.list)
        XCTAssertEqual(read.list.ownerCheck, .current)
        let gate = fixture.orders.hub.gate
        XCTAssertTrue(gate.active, "同一身份恢复不能丢弃已经收到的 Retry-After")
        guard gate.active else { return }
        checkDeadline(read)
        try await exerciseBlockedEntries(read, pending: pending)
        fixture.orders.checkSession()
        await quietWindow()
        assertSingle(read.tap, order: read.order)
        checkDeadline(read)
    }

    private func checkDeadline(_ read: Interrupted) {
        let gate = fixture.orders.hub.gate
        let before = millis
        let remaining = gate.remainingMillis
        let after = millis
        XCTAssertTrue(gate.blocked)
        XCTAssertFalse(gate.sendAllowed())
        XCTAssertGreaterThan(remaining, 0)
        XCTAssertGreaterThanOrEqual(after + remaining + 10, read.earliest, "不得缩短原禁用期或退回默认 5 秒")
        XCTAssertLessThanOrEqual(before + remaining, read.latest + 10, "恢复身份或重复核对时不能重新计满 60 秒")
    }

    private func exerciseBlockedEntries(_ read: Interrupted, pending: PendingTrackService) async throws {
        let list = read.list
        let before = list.snapshot
        XCTAssertTrue(list.gate === fixture.orders.hub.gate)
        XCTAssertTrue(before.blocked)
        XCTAssertEqual(before.nextCursor, "local-next-page")
        XCTAssertFalse(before.canLoadMore)
        XCTAssertFalse(list.loadMore())
        XCTAssertFalse(list.refresh())
        XCTAssertFalse(list.setPlatform("jd"))
        XCTAssertFalse(list.submitSearch())
        XCTAssertEqual(list.snapshot.query, before.query)
        XCTAssertTrue(pending.state.blocked)
        pending.refresh()
        if let current = read.detail {
            XCTAssertTrue(current.gate === list.gate)
            XCTAssertEqual(current.ownerCheck, .current)
            XCTAssertTrue(current.snapshot.blocked)
            XCTAssertFalse(current.refresh())
        }
        try await waitForRetry(read.tap.container, enabled: false)
        let button = try retry(in: read.tap.container, enabled: false)
        if button.traits.contains(.notEnabled) {
            A11yTree.activate(button)
        }
        await canvas.pump()
        assertSingle(read.tap, order: read.order)
        try await openAnotherDetail(list)
        XCTAssertEqual(list.snapshot.items, before.items)
    }

    private func openAnotherDetail(_ list: OrderListController) async throws {
        let other = try RetryOrder(.reversed)
        let router = fixture.routing.router
        let path = routeIDs
        router.open(RouteRequest(route: "OrderDetail", values: ["order_id": .string(other.id)], from: .inApp))
        let route = try XCTUnwrap(router.path.last)
        XCTAssertEqual(routeIDs, path + [route.id])
        guard routeIDs == path + [route.id] else { return }
        defer { router.path.removeLast() }
        let controller = fixture.orders.detailPage(route).controller
        XCTAssertTrue(controller.gate === list.gate)
        XCTAssertEqual(controller.owner, list.owner)
        controller.start()
        await canvas.pump()
        XCTAssertTrue(controller.snapshot.blocked)
        XCTAssertFalse(controller.retry())
        XCTAssertFalse(controller.refresh())
        XCTAssertEqual(controller.inFlight, 0)
    }

    private func replaceIdentity(detail: Bool, account: String) async throws {
        defer { fixture.store.stopFailing() }
        let host = detail ? nil : DeferredLimitMount()
        let read = try await interrupt(detail: detail, host: host)
        let client = fixture.network.client
        let generation = client.sessionGeneration
        let previous = read.list.owner
        XCTAssertEqual(previous.account, "user-a")
        await detachBeforeSwitch(read, host: host)
        if account == previous.account {
            // 只变持久登录世代。账号、凭据文本、网络层会话编号均相同。
            try fixture.tokens.save(access: "at", refresh: "rt", scope: "full", account: account)
            XCTAssertEqual(client.sessionGeneration, generation)
        } else {
            client.signOut()
            try fixture.tokens.save(access: "at-b", refresh: "rt-b", scope: "full", account: account)
            XCTAssertNotEqual(client.sessionGeneration, generation)
        }
        fixture.login.phone.record(true, generation: client.sessionGeneration)
        fixture.store.stopFailing()
        fixture.orders.checkSession()
        XCTAssertTrue(read.list.isLeft)
        let gate = fixture.orders.hub.gate
        let watch = gate.$blocked.sink { XCTAssertFalse($0, "旧身份暂存的限流不能禁用新会话") }
        defer { watch.cancel() }
        fixture.routing.router.path.removeAll()
        fixture.orders.checkSession()
        await settle()
        let early = calls.dropFirst(read.tap.baseline + 1).map(\.path)
        XCTAssertEqual(calls.count, read.tap.baseline + 1, "换代后未挂新页时的请求 \(early)")
        XCTAssertNil(fixture.orders.listConfig, "新列表应在独立装载时才创建")
        XCTAssertFalse(gate.active)
        XCTAssertTrue(gate.sendAllowed())
        XCTAssertLessThan(millis, read.earliest, "必须在旧限流本应有效时核对新身份")
        let baseline = calls.count
        let fresh = try await mountList(read.order)
        XCTAssertEqual(fresh.owner.account, account)
        XCTAssertNotNil(fresh.owner.loginEpoch)
        XCTAssertNotEqual(fresh.owner.loginEpoch, previous.loginEpoch)
        try await verifyNewRetry(read.order, list: fresh, detail: detail)
        let newReads = calls.dropFirst(baseline).filter { $0.path != "/v1/orders/pending-tracks" }
        let expected = ["/v1/orders"] + Array(repeating: read.order.path, count: detail ? 2 : 1)
        XCTAssertEqual(newReads.map(\.path), expected, "新页只允许首次读取及主动的重试，不得附带旧请求")
        XCTAssertTrue(calls.dropFirst(baseline).allSatisfy { $0.method == "GET" })
        XCTAssertLessThan(millis, read.earliest)
    }

    private func verifyNewRetry(_ order: RetryOrder, list: OrderListController, detail: Bool) async throws {
        let current: OrderDetailController? = if detail {
            try await mountDetail(order)
        } else {
            nil
        }
        if let current {
            XCTAssertEqual(current.owner, list.owner)
            XCTAssertFalse(current.snapshot.blocked)
        }
        XCTAssertFalse(list.snapshot.blocked)
        fixture.orders.checkSession()
        try await waitForRetry(detail ? "order.amounts" : order.card)
        let fresh = try await begin(order, detail: detail)
        finish(fresh, with: try order.repair())
        let key = detail ? "orderDetail.amount.rebate" : order.card + ".amount.right"
        await waitForAmount(key, value: OrderVisualData.money(450), in: fresh.container)
        assertSingle(fresh, order: order)
        XCTAssertEqual(list.snapshot.items.first, order.wanted.summary)
        if let current {
            XCTAssertEqual(current.snapshot.detail, order.wanted)
        }
    }
}

extension OrderDeferredLimitTests {
    private func detachBeforeSwitch(_ read: Interrupted, host: DeferredLimitMount?) async {
        if let host {
            // Window.close 与 SwiftUI 拆树不在同一时刻。让旧根在换代前离开，避免它观察到 sessionEpoch 后
            // 提前装载新列表与待跟单。旧执行器仍须等到真正换代才离开，此处不主动 leave。
            XCTAssertTrue(host.displayed)
            host.mounted = false
            let detached = await canvas.wait { nodes in
                !host.displayed && !nodes.contains { $0.inside(read.order.card) }
            }
            XCTAssertTrue(detached, "旧订单路由必须在身份恢复前离场")
        }
        canvas.close()
        await settle()
        XCTAssertTrue(canvas.window.isHidden)
        XCTAssertNil(canvas.window.rootViewController)
        XCTAssertTrue(fixture.orders.listConfig?.controller === read.list)
        XCTAssertFalse(read.list.isLeft)
        XCTAssertEqual(read.list.ownerCheck, .unknown)
        assertSingle(read.tap, order: read.order)
    }

    private func restoreAfterExpiry(detail: Bool) async throws {
        defer { fixture.store.stopFailing() }
        let read = try await interrupt(detail: detail, seconds: 1)
        let order = read.order
        await quietWindow()
        XCTAssertGreaterThan(millis, read.latest)
        assertSingle(read.tap, order: order)

        // 原限流已到期。无论是恢复时补读，还是另按一次重试，都只能读取原单一次。
        let baseline = calls.count
        script.on("GET " + order.path, try order.repair())
        fixture.store.stopFailing()
        fixture.orders.checkSession()
        let gate = fixture.orders.hub.gate
        XCTAssertEqual(read.list.ownerCheck, .current)
        XCTAssertFalse(gate.active, "已到期的 Retry-After 不得在恢复时重启")
        XCTAssertTrue(gate.sendAllowed())
        let watch = gate.$blocked.sink { XCTAssertFalse($0) }
        defer { watch.cancel() }
        fixture.orders.checkSession()
        await canvas.pump()
        if calls.count == baseline {
            try await waitForRetry(read.tap.container)
            let tap = try await begin(order, detail: detail)
            finish(tap, with: try order.repair())
        }
        let key = detail ? "orderDetail.amount.rebate" : order.card + ".amount.right"
        await waitForAmount(key, value: OrderVisualData.money(450), in: read.tap.container)
        await canvas.pump()
        let request = try XCTUnwrap(calls.dropFirst(baseline).first)
        let retry = Attempt(request: request, baseline: baseline, path: read.tap.path, container: read.tap.container)
        assertSingle(retry, order: order)
        XCTAssertEqual(read.list.snapshot.items.first, order.wanted.summary)
        if let current = read.detail {
            XCTAssertEqual(current.snapshot.detail, order.wanted)
        }
    }
}

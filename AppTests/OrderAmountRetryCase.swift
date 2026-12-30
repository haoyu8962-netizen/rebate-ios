@testable import Couli
import CouliNetwork
import Foundation
import OrderCore
import Orders
import Router
import SwiftUI
import UIKit
import XCTest

/// 两页都从 AppOrders 真路由组装。OrderVisualStub 的 hold 不能放行，借用可按请求序号放行的本机 URLProtocol。
@MainActor
class OrderAmountRetryCase: XCTestCase {
    typealias Reply = WalletStubProtocol.Reply
    typealias Call = WalletStubProtocol.Recorded

    struct Attempt {
        let request: Call
        let baseline: Int
        let path: [UUID]
        let container: String
    }

    private let suite = "order-local-retry-" + UUID().uuidString
    let script = WalletScript()
    var fixture: OrdersAppFixture!
    var canvas: A11yCanvas!
    var probe: A11yProbes!
    private(set) var copies = 0

    var elements: [A11yNode] {
        A11yTree.elements(canvas.root)
    }

    var stops: [String] {
        A11yTree.stops(canvas.root).compactMap(\.accessibilityLabel)
    }

    var routeIDs: [UUID] {
        fixture.routing.router.path.map(\.id)
    }

    var calls: [Call] {
        WalletStubProtocol.requests
    }

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
        A11yAudit.installTap(self, voiceOver: true)
        WalletStubProtocol.reset()
        script.ok("GET /v1/config", MeSamples.config)
        script.ok("GET /v1/orders/pending-tracks", #"{"items":[]}"#)
        script.install()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        fixture = OrdersAppFixture.make(suiteName: suite, defaults: defaults,
                                        configuration: WalletStubProtocol.configuration())
        let now = try OrderVisualData.nowMillis()
        fixture.orders.clock = { now }
        XCTAssertNil(fixture.orders.clipboard)
    }

    override func tearDown() async throws {
        canvas?.close()
        canvas = nil
        fixture?.routing.router.path.removeAll()
        fixture?.orders.listConfig?.controller.leave()
        fixture = nil
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        WalletStubProtocol.reset()
        try await super.tearDown()
    }

    func mount(_ view: some View) {
        canvas?.close()
        probe = A11yProbes()
        canvas = A11yCanvas(AnyView(view.environmentObject(fixture.orders)), width: 390, height: 1500,
                            probe: probe.probe)
    }

    func mountList(_ order: RetryOrder, filtered: Bool = false,
                   hidden: Bool = false) async throws -> OrderListController {
        script.ok("GET /v1/orders", try order.listJSON())
        fixture.orders.mask.set(hidden)
        let destination = RouteDestination(route: "OrderList")
        let page = fixture.orders.listPage(destination)
        let query = filtered
            ? OrderConditions(scope: order.scope, group: "estimating", platform: "jd", month: "2026-09", keyword: "水杯")
            : OrderConditions(scope: order.scope)
        page.controller.restore(query)
        page.copy = { [weak self] _ in self?.copies += 1; return true }
        mount(OrderListRouteView(destination: destination))
        await waitForCard(order)
        XCTAssertEqual(page.controller.snapshot.phase, .content)
        XCTAssertEqual(page.controller.snapshot.items.first?.orderId, order.id)
        XCTAssertEqual(page.controller.snapshot.query.scope, order.scope)
        XCTAssertEqual(page.controller.snapshot.query.keyword, query.keyword)
        XCTAssertEqual(page.controller.snapshot.query.group, query.group)
        XCTAssertEqual(page.controller.snapshot.query.platform, query.platform)
        XCTAssertEqual(page.controller.snapshot.query.month, query.month)
        return page.controller
    }

    func waitForCard(_ order: RetryOrder) async {
        let ready = await canvas.wait { nodes in
            nodes.contains { $0.isButton && $0.inside(order.card) && $0.id == order.summaryID }
        }
        XCTAssertTrue(ready, A11yTree.dump(elements))
    }

    func mountDetail(_ order: RetryOrder, data: [String: Any]? = nil) async throws -> OrderDetailController {
        script.ok("GET " + order.path, try RetryOrder.json(data ?? order.missing))
        let router = fixture.routing.router
        router.open(RouteRequest(route: "OrderDetail", values: ["order_id": .string(order.id)], from: .inApp))
        let destination = try XCTUnwrap(router.path.last)
        XCTAssertEqual(destination.route, "OrderDetail")
        mount(NavigationStack(path: .constant([destination])) {
            Color.clear.navigationDestination(for: RouteDestination.self) { OrderDetailRouteView(destination: $0) }
        })
        let ready = await canvas.wait { nodes in nodes.contains { $0.id == "orderDetail.status" } }
        XCTAssertTrue(ready, A11yTree.dump(elements))
        let controller = try XCTUnwrap(fixture.orders.details[destination.id]?.controller)
        controller.copy = { [weak self] _ in self?.copies += 1; return true }
        XCTAssertEqual(controller.snapshot.phase, .content)
        XCTAssertEqual(controller.snapshot.detail?.summary.orderId, order.id)
        return controller
    }

    func retry(in container: String, enabled: Bool = true) throws -> A11yNode {
        let candidates = elements.filter { $0.inside(container) && $0.label == "重试" && $0.isButton }
        let node = try XCTUnwrap(candidates.count == 1 ? candidates.first : nil, A11yTree.dump(elements))
        XCTAssertEqual(node.traits.contains(.notEnabled), !enabled)
        XCTAssertTrue(stops.contains(node.label))
        XCTAssertFalse(node.frame.isEmpty)
        XCTAssertTrue(canvas.window.bounds.contains(node.frame))
        return node
    }

    /// 读屏元素收到聚焦通知本身没有业务动作。只对金额区的独立重试做默认激活，决不点卡片或复制。
    func begin(_ order: RetryOrder, detail: Bool = false, twice: Bool = false) async throws -> Attempt {
        let container = detail ? "order.amounts" : order.card
        script.on("GET " + order.path, .hold)
        let baseline = calls.count
        let path = routeIDs
        let focus = try retry(in: container)
        focus.object.accessibilityElementDidBecomeFocused()
        await canvas.pump(0.15)
        XCTAssertEqual(calls.count, baseline, "聚焦不能发请求")
        XCTAssertEqual(copies, 0)
        XCTAssertEqual(routeIDs, path)
        let button = try retry(in: container)
        guard !button.traits.contains(.notEnabled), routeIDs == path, calls.count == baseline, copies == 0 else {
            throw FixtureError.invalidControl
        }
        A11yPostTap.clear()
        XCTAssertTrue(A11yTree.activate(button))
        if twice {
            A11yTree.activate(button)
        }
        await waitUntil("重试没有发出单笔详情请求") { self.calls.count > baseline }
        let request = try XCTUnwrap(calls.dropFirst(baseline).first)
        await waitUntil("该笔读取没有挂起") { WalletStubProtocol.heldIds.contains(request.id) }
        await canvas.pump(0.2)
        let tap = Attempt(request: request, baseline: baseline, path: path, container: container)
        assertSingle(tap, order: order)
        return tap
    }

    private enum FixtureError: Error { case invalidControl }

    func assertSingle(_ tap: Attempt, order: RetryOrder) {
        XCTAssertEqual(calls.count, tap.baseline + 1, "必须只读一笔，禁止刷新列表、重取其他订单或写入")
        XCTAssertEqual(tap.request.method, "GET")
        XCTAssertEqual(tap.request.path, order.path)
        XCTAssertTrue(tap.request.query.isEmpty)
        XCTAssertTrue(tap.request.body.isEmpty)
        XCTAssertEqual(routeIDs, tap.path)
        XCTAssertEqual(copies, 0)
    }

    func finish(_ tap: Attempt, with reply: Reply) {
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(tap.request.id))
        WalletStubProtocol.release(tap.request.id, with: reply)
    }

    func waitForAmount(_ key: String, value: String, in container: String) async {
        let ready = await canvas.wait { nodes in
            self.probe[key]?.text == value &&
                !nodes.contains { $0.inside(container) && $0.isButton && $0.label == "重试" }
        }
        XCTAssertTrue(ready, "未显示补取后的 \(key)\n" + A11yTree.dump(elements))
        XCTAssertFalse(elements.contains { $0.inside(container) && $0.label.contains("加载失败") })
    }

    func waitForRetry(_ container: String, enabled: Bool = true) async throws {
        let ready = await canvas.wait { nodes in
            nodes.contains {
                $0.inside(container) && $0.isButton && $0.label == "重试" && $0.traits.contains(.notEnabled) != enabled
            }
        }
        XCTAssertTrue(ready, A11yTree.dump(elements))
        _ = try retry(in: container, enabled: enabled)
    }
}

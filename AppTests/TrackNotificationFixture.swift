@testable import Couli
import CouliNetwork
import Foundation
import OrderCore
import Orders
import Product
import ProductSearch
import SwiftUI
import UIKit
import XCTest

/// AppOrders 构造时会读取系统通知状态。这里只装配原生页面，以内存端口同时替换通知状态、权限申请与 API。
@MainActor
final class TrackNotificationPorts: OrderApi, OrderListEnv, PendingTrackEnv, SearchApi {
    let hub: OrderSessionHub
    private let owner = OrderOwner(account: "local-member", key: "local-member-1", member: true)
    var rows: [[String: Any]]
    private(set) var calls: [ApiCall] = []
    private(set) var requests = 0
    private(set) var prompts = 0
    private(set) var waiting: CheckedContinuation<Void, Never>?
    private(set) var completed = 0
    var shouldWait = false
    var decision = PendingTrackRaw.granted

    init(hub: OrderSessionHub, rows: [[String: Any]]) {
        self.hub = hub
        self.rows = rows
    }

    var requestedBefore: Bool {
        // AppOrders I03。iOS 已拒绝时也算决定过。
        hub.notification == PendingTrackRaw.denied
    }

    func currentOwner() -> OrderOwner {
        owner
    }

    func isCurrent(_ candidate: OrderOwner) -> Bool {
        candidate == owner
    }

    func now() -> Int64 {
        1_791_772_200_000
    }

    func requestPush(isValid: @escaping @MainActor () -> Bool) async {
        requests += 1
        defer { completed += 1 }
        guard isValid() else { return }
        if shouldWait {
            await withCheckedContinuation { waiting = $0 }
        }
        guard isValid() else { return }
        prompts += 1
        hub.notification = decision
    }

    func finishWaiting() {
        let current = waiting
        waiting = nil
        current?.resume()
    }

    func send(_ call: ApiCall, isValid: @escaping @Sendable () -> Bool,
              sendAllowed: @escaping @Sendable () -> Bool, expected _: RequestOwnership?) async -> ApiResult {
        guard isValid(), sendAllowed() else { return .localReject(reason: "cancelled") }
        calls.append(call)
        let data: [String: Any]
        switch call.operationId {
        case "listOrders": data = OrderVisualStub.emptyPage
        case "listPendingTracks": data = ["items": rows]
        case "dismissPendingTrack": data = [:]
        default:
            XCTFail("出现非预期的订单调用 \(call.operationId)")
            return .localReject(reason: "unexpected")
        }
        do {
            let bytes = try JSONSerialization.data(withJSONObject: data)
            return .success(data: bytes, traceId: nil, idempotencyKey: nil)
        } catch {
            XCTFail("本机样例无法编码 \(error)")
            return .localReject(reason: "fixture")
        }
    }

    func send(_ call: ApiCall, isValid _: @escaping @Sendable () -> Bool) async -> ApiResult {
        XCTFail("本机商品种子不需要商品请求 \(call.operationId)")
        return .localReject(reason: "unexpected")
    }

    func send(_ call: ApiCall, isValid: @escaping @Sendable () -> Bool,
              expected _: RequestOwnership?) async -> ApiResult {
        await send(call, isValid: isValid)
    }
}

@MainActor
final class TrackNotificationFixture {
    private let suite: String
    let defaults: UserDefaults
    let ports: TrackNotificationPorts
    let hub: OrderSessionHub
    let orders: PendingTrackService
    let page: OrderListPageConfig
    private(set) var product: ProductDetailController?
    private(set) var slot: PendingTrackService?
    private(set) var canvas: A11yCanvas

    init(_ test: XCTestCase, rows: [[String: Any]]) throws {
        try A11yTree.enable(test)
        let name = "local-order-push-" + UUID().uuidString
        suite = name
        defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        hub = OrderSessionHub(defaults: defaults, notification: PendingTrackRaw.notDetermined)
        ports = TrackNotificationPorts(hub: hub, rows: rows)
        orders = PendingTrackService(api: ports, hub: hub, env: ports)
        let list = OrderListController(api: ports, gate: hub.gate, env: ports, cache: nil)
        page = OrderListPageConfig(
            controller: list,
            texts: OrderDraftTexts(),
            mask: AmountMaskStore(defaults: defaults),
            pendingTrack: orders
        )
        let instant = ports.now()
        page.now = { instant }
        canvas = A11yCanvas(AnyView(OrdersScreen(config: page)), width: 390, height: 1550)
    }

    func showProduct(_ platform: String) throws {
        var card = try XCTUnwrap(DebugFakeSearch.first(platform).first)
        card["image"] = NSNull()
        let key = try XCTUnwrap(card["product_key"] as? String)
        let controller = ProductDetailController(api: ports, platform: platform, productKey: key,
                                                 itemRef: card["item_ref"] as? String) {
            ["loggedIn": true, "privacy": "consented"]
        }
        controller.startSeeded(card)
        XCTAssertEqual(controller.snapshot.phase, .content)
        let detail = ProductPageConfig(controller: controller, texts: AppSearchTexts())
        let service = PendingTrackService(api: ports, hub: hub, env: ports)
        detail.pendingTrack = AnyView(PendingTrackSlotView(
            host: PendingTrackSlotHost(service: service), texts: page.texts, padded: true, onHelp: {
                XCTFail("通知按钮不应打开帮助")
            }
        ))
        canvas.close()
        product = controller
        slot = service
        canvas = A11yCanvas(AnyView(ProductDetailScreen(config: detail)), width: 390, height: 1250)
        service.refresh(onlyPlatform: platform)
    }

    func backToOrders() {
        canvas.close()
        product?.leave()
        slot?.leave()
        product = nil
        slot = nil
        canvas = A11yCanvas(AnyView(OrdersScreen(config: page)), width: 390, height: 1550)
    }

    func close() {
        canvas.close()
        product?.leave()
        slot?.leave()
        orders.leave()
        page.controller.leave()
        ports.finishWaiting()
        defaults.removePersistentDomain(forName: suite)
    }
}

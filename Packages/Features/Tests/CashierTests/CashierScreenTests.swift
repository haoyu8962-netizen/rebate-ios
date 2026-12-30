@testable import Cashier
import CashierCore
import CouliNetwork
import Generated
import SwiftUI
import UIKit
import XCTest

/// 验收用的原生业务页只在测试包内，不注册路由、不启动渠道、不连网。
@MainActor
private final class TestStore: CashierHost, CashierSDK {
    var owner: RequestOwnership? = RequestOwnership(account: "fixture", generation: 1, epoch: 1)
    var availability = CashierAvailability(enabled: true, registered: ["sandbox"], offeredOnIOS: ["sandbox"],
                                           channels: [.wechatPay, .alipay])
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var callback: (@MainActor (CashierReturn) -> Void)?

    func copyPaymentID(_: String) {}
    func contactSupport() {}
    func available(_: PayChannel) -> Bool {
        true
    }

    func start(_: CashierLaunch, returned: @escaping @MainActor (CashierReturn) -> Void) -> Bool {
        callback = returned
        return true
    }
}

private struct TestPayment: CashierAPI {
    func send(_ call: ApiCall, isValid: @escaping @Sendable () -> Bool, sendAllowed: @escaping @Sendable () -> Bool,
              expected _: RequestOwnership?) async -> ApiResult {
        guard isValid(), sendAllowed() else { return .localReject(reason: "closed") }
        var object: [String: Any] = [
            "pay_order_id": "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5b10", "pay_channel": "alipay",
            "biz_type": "sandbox", "biz_ref": "sample", "amount_fen": 1, "refunded_fen": 0,
            "created_at": "2027-01-15T08:00:00Z", "expire_at": "2027-01-15T08:15:00Z", "closed_at": NSNull(),
        ]
        switch call.operationId {
        case "createPayOrder":
            object["status"] = "PENDING"
            object["paid_at"] = NSNull()
            object["launch"] = ["order_str": "fixture"]
        case "payOrderReturned":
            object = [:]
        case "getPayOrder":
            object["status"] = "PAID"
            object["paid_at"] = "2027-01-15T08:01:00Z"
        default:
            return .localReject(reason: "unavailable")
        }
        return .success(data: try? JSONSerialization.data(withJSONObject: object), traceId: nil, idempotencyKey: nil)
    }
}

@MainActor
final class CashierScreenTests: XCTestCase {
    private let store = TestStore()

    private func make() throws -> CashierController {
        let quote = try XCTUnwrap(CashierQuote(type: "sandbox", reference: "sample", title: "收银台测试订单",
                                               amountFen: 1, expires: store.now.addingTimeInterval(900)))
        return try XCTUnwrap(CashierController(quote: quote, host: store, api: TestPayment(), sdk: store))
    }

    func testDraftFormatsIntegerAmountAndChannel() throws {
        let cashier = try make()
        let copy = CashierDraftCopy.copy
        XCTAssertEqual(copy.format("confirm", quote: cashier.quote, state: cashier.state), "确认支付 ¥0.01")
        XCTAssertEqual(copy.format("keep", quote: cashier.quote, state: cashier.state), "继续用微信支付")
        cashier.choose(.alipay)
        XCTAssertEqual(copy.format("keep", quote: cashier.quote, state: cashier.state), "继续用支付宝")
        XCTAssertFalse(copy.format("deadline", quote: cashier.quote, state: cashier.state).contains("{"))
        XCTAssertFalse(copy.format("deadline", quote: cashier.quote, state: cashier.state).isEmpty)
    }

    func testLightAndLargeDarkCashierRenderWithoutOrdering() async throws {
        let regular = try make()
        try await show(regular, name: "cashier", large: false)
        let large = try make()
        try await show(large, name: "cashier-large", large: true)
        XCTAssertNil(store.callback)
    }

    func testPaidResultAfterChannelReturnAndReadback() async throws {
        let cashier = try make()
        cashier.choose(.alipay)
        cashier.confirm()
        try await reach(.waitingForSDK, cashier)
        let returned = try XCTUnwrap(store.callback)
        returned(.needsConfirmation)
        try await reach(.paid, cashier)
        try await show(cashier, name: "cashier-paid", large: false)
    }

    private func reach(_ step: CashierStage, _ controller: CashierController) async throws {
        let end = Date().addingTimeInterval(5)
        while step != controller.state.stage, Date() < end {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(controller.state.stage, step)
    }

    private func show(_ controller: CashierController, name: String, large: Bool) async throws {
        let root = NavigationStack {
            CashierScreen(controller: controller, copy: CashierDraftCopy.copy)
        }
        .environment(\.scenePhase, .active)
        .environment(\.colorScheme, large ? .dark : .light)
        .dynamicTypeSize(large ? .accessibility2 : .large)
        let hosting = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: large ? 320 : 390, height: large ? 700 : 844))
        window.overrideUserInterfaceStyle = large ? .dark : .light
        hosting.overrideUserInterfaceStyle = window.overrideUserInterfaceStyle
        window.rootViewController = hosting
        window.isHidden = false
        defer { window.isHidden = true }
        hosting.view.frame = window.bounds
        hosting.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        // 包测试没有宿主 UI 场景，按和组件快照相同的方式渲染实际图层。
        let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { context in
            hosting.view.layer.render(in: context.cgContext)
        }
        XCTAssertGreaterThan(try XCTUnwrap(picture.pngData()).count, 12000)
        let attachment = XCTAttachment(image: picture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(picture.size, window.bounds.size)
        XCTAssertNotEqual(controller.state.stage, .disabled)
    }
}

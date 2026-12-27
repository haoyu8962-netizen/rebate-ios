@testable import Couli
import Foundation
import UIKit
import XCTest

/// 系统自动化能列出部分非读屏元素。用真实商品页面和真实购买流程单独检查旁白的停留项。
@MainActor
final class PurchaseModalAccessibilityTests: ProductVisualTestCase {
    func testPurchaseAuthorizationIsolatesUnderlyingProductAndResetsOnClose() async throws {
        try A11yTree.enable(self)
        let page = try await open("tb_coupon_range", statuses: ["taobao": "on"]).0
        let window = try XCTUnwrap(page.window)
        let buy = try XCTUnwrap(A11yTree.node("product.buy", in: window))
        AppStubProtocol.install { request in
            if request.path.hasSuffix("/open") {
                return .json(status: 200, body: #"""
                {"code":30101,"msg":"","trace_id":"t","data":{
                "auth_methods":["web_code"],"state":"demo","auth_url":"https://oauth.example.invalid/?state=demo"}}
                """#)
            }
            return .json(status: 200, body: #"{"code":0,"msg":"","trace_id":"t","data":{}}"#)
        }
        XCTAssertTrue(A11yTree.activate(buy))
        let go = try await find("purchase.auth.go", in: window)
        let foreground = A11yTree.elements(window)
        XCTAssertTrue(go.isButton)
        try assertProductHidden(in: window)
        let close = try XCTUnwrap(foreground.first { $0.label == "关闭" && $0.isButton })
        XCTAssertTrue(A11yTree.activate(close))
        let retry = try await find("purchase.auth.retry", in: window)
        try assertProductHidden(in: window)
        XCTAssertTrue(A11yTree.escape(from: retry.object))
        _ = try await find("product.buy", in: window)
        XCTAssertFalse(A11yTree.elements(window).contains { $0.id == "purchase.auth.go" })
    }

    func testPriceConfirmationIsolatesProductAndRestoresOnCancel() async throws {
        try A11yTree.enable(self)
        let page = try await open("tb_coupon_range", statuses: ["taobao": "on"]).0
        let window = try XCTUnwrap(page.window)
        let buy = try XCTUnwrap(A11yTree.node("product.buy", in: window))
        AppStubProtocol.install { request in
            if request.path.hasSuffix("/open") {
                return .json(status: 200, body: #"""
                {"code":0,"msg":"","trace_id":"t","data":{
                "attempt_id":"0199a3b4-5c6d-7e8f-9a0b-000000000001",
                "jump":{"primary":{"type":"h5","value":"https://shop.example.invalid/show"},
                "fallbacks":[],"expire_at":"2099-05-06T08:00:00Z"},
                "price_changed":true,"old_final_price_fen":4678,"new_final_price_fen":4990,
                "new_link_id":"t-price-r1","requote_failed":false,"new_rebate_min_fen":131,
                "new_rebate_max_fen":250,"availability":"ok"}}
                """#)
            }
            return .json(status: 200, body: #"{"code":0,"msg":"","trace_id":"t","data":{}}"#)
        }
        XCTAssertTrue(A11yTree.activate(buy))
        let cancel = try await find("purchase.dialog.cancel", in: window)
        try assertProductHidden(in: window)
        // #24 test-change：原生确认框支持系统辅助功能返回。点按取消与恢复交互另由 TradeSmokeTests 验证。
        let labels = A11yTree.elements(window).map(\.label).joined(separator: " ")
        XCTAssertTrue(labels.contains("价格已变动"), labels)
        XCTAssertTrue(labels.contains("之前（券后） 46.78 元"), labels)
        XCTAssertTrue(labels.contains("现在 49.9 元"), labels)
        XCTAssertTrue(labels.contains("继续购买？最终价格以下单页为准"), labels)
        XCTAssertTrue(cancel.isButton && cancel.label == "取消")
        XCTAssertTrue(A11yTree.elements(window).contains { $0.isButton && $0.label == "继续购买" })
        XCTAssertTrue(A11yTree.escape(from: cancel.object))
        _ = try await find("product.buy", in: window)
        XCTAssertNil(A11yTree.node("purchase.dialog.cancel", in: window))
    }

    // #24 test-change 遍历窗口的所有子视图也能进入系统弹窗背后的导航栏。
    // 确认 UIKit 实际隔离了前景，再查前景的朗读元素。外部 UI 测试另从整个 App 的系统快照验标题、返回与恢复。
    private func assertProductHidden(in window: UIWindow, line: UInt = #line) throws {
        let all = A11yTree.elements(window)
        XCTAssertFalse(all.contains { $0.id.hasPrefix("product.") }, A11yTree.dump(all), line: line)
        let controller = try XCTUnwrap(window.rootViewController?.presentedViewController, line: line)
        let container = try XCTUnwrap(controller.presentationController?.containerView, line: line)
        XCTAssertTrue(container.window === window, line: line)
        XCTAssertTrue(hasModalBarrier(in: container), "弹窗必须隔离背景辅助功能", line: line)
        let nodes = A11yTree.elements(container)
        XCTAssertTrue(nodes.contains { $0.isButton && $0.id.hasPrefix("purchase.") }, A11yTree.dump(nodes), line: line)
        XCTAssertFalse(nodes.contains { ["商品详情", "返回"].contains($0.label) || $0.id == "BackButton" },
                       A11yTree.dump(nodes), line: line)
    }

    private func hasModalBarrier(in view: UIView) -> Bool {
        guard !view.isHidden, view.alpha > 0, !view.bounds.isEmpty else { return false }
        return view.accessibilityViewIsModal || view.subviews.contains { hasModalBarrier(in: $0) }
    }

    private func find(_ id: String, in window: UIWindow) async throws -> A11yNode {
        for _ in 0..<70 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if A11yTree.elements(window).contains(where: { $0.id == id }) {
                break
            }
        }
        try await Task.sleep(nanoseconds: 450_000_000)
        let nodes = A11yTree.elements(window)
        return try XCTUnwrap(nodes.first { $0.id == id }, id + " 未出现。 " + A11yTree.dump(nodes))
    }
}

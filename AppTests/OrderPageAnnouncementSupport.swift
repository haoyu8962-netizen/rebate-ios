@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import UIKit
import XCTest

/// app-order-list §6 V-3、界面规则总则「结果变化要播报」。生产订单路由和读屏出口，订单与商品图只用本机替身。
@MainActor
class OrderPageAnnouncementTestCase: OrderVisualTestCase {
    let updated = "订单列表已更新"
    let end = "没有更多了"
    let query = "纯牛奶"
    let cursor = "visual-next-2"
    let focus = A11yProbes()

    var calls: [OrderVisualStub.Recorded] {
        OrderVisualStub.orderRequests
    }

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
        A11yAudit.installTap(self, voiceOver: true)
    }

    func start(_ script: OrderVisualStub.Script, phase: OrderListPhase = .content,
               canvas: OrderVisualHost.Canvas = .init()) async throws -> (OrderVisualHost, OrderListPageConfig) {
        let page = try fresh(script)
        let sink = focus
        page.probes.probe = A11yProbes.addingFocus(to: page.probes.probe) { sink.recordFocus($0) }
        await page.showList(canvas)
        try await settled(page, phase)
        return try (page, XCTUnwrap(page.orders.listConfig))
    }

    /// 用执行器与帧稳定判断结算。不能因待验播报缺失而跳过结算、请求或画面检查。
    func settled(_ page: OrderVisualHost, _ phase: OrderListPhase = .content) async throws {
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        let image = await page.stable { _, _ in
            let state = controller.snapshot
            return state.phase == phase && !state.refreshing && !state.loadingMore && controller.inFlight == 0
        }
        XCTAssertNotNil(image)
        XCTAssertEqual(controller.snapshot.phase, phase)
        XCTAssertFalse(controller.snapshot.identityPending)
        XCTAssertTrue(calls.allSatisfy { $0.method == "GET" && $0.path == "/v1/orders" })
    }

    /// 只从已有自购样例派生不同编号。同一编号用于检查跨页去重。
    func orders(_ indices: ClosedRange<Int>, next: String? = nil) throws -> [String: Any] {
        let data = try OrderVisualData.page("list_self")
        let sample = try XCTUnwrap(OrderVisualData.items(data).first)
        let rows = indices.map { index in
            OrderVisualData.change(sample, [
                "order_id": "LOCAL_\(index)", "order_no": String(format: "37412345678901%05d", index),
            ])
        }
        return OrderVisualData.change(data, ["items": rows, "next_cursor": next.map { $0 as Any } ?? NSNull()])
    }

    func button(_ id: String, on page: OrderVisualHost) throws -> A11yNode {
        let matches = try A11yTree.elements(XCTUnwrap(page.window)).filter { $0.id == id && $0.isButton }
        XCTAssertEqual(matches.count, 1, id)
        let match = try XCTUnwrap(matches.first)
        XCTAssertFalse(match.traits.contains(.notEnabled))
        return match
    }

    /// GET 第一次传输按当前脚本断连。记录请求时替身已经选好响应，切换脚本只影响退避后的补发。
    /// 同一业务请求跨帧，在真实发出后、补发前检查不能提前报完成。
    func afterDisconnect(_ previous: Int, key: String, reply: OrderVisualStub.Reply) async {
        await waitUntil("首个 GET 未到本机替身") { self.calls.count > previous }
        OrderVisualStub.update { $0.pages[key] = reply }
        XCTAssertEqual(calls.count, previous + 1)
        await quietWindow(0.1)
        XCTAssertEqual(calls.count, previous + 1)
        silent("请求仍未完成")
    }

    func silent(_ context: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(A11yPostTap.announcements.isEmpty, "\(context) \(A11yPostTap.posts)", file: file, line: line)
    }

    /// 整句等值，不能夹带关键词、单号、金额或多读卡片。读完后留出观察窗口，拒绝重复与补发。
    func one(_ text: String, file: StaticString = #filePath, line: UInt = #line) async {
        let posts = A11yPostTap.announcements
        XCTAssertEqual(posts.count, 1, "结果只读一次 \(posts)", file: file, line: line)
        XCTAssertEqual(posts.first?.text, text, file: file, line: line)
        XCTAssertEqual(posts.first?.queued, true, "成功结果应排队", file: file, line: line)
        for result in posts.compactMap(\.text) {
            A11yAudit.finishAnnouncement(result)
        }
        await quietWindow(0.4)
        XCTAssertEqual(A11yPostTap.announcements.map(\.text), [text], file: file, line: line)
        A11yPostTap.clear()
    }

    func visible(_ id: String, equals text: String, page: OrderVisualHost) throws {
        let window = try XCTUnwrap(page.window)
        let node = try XCTUnwrap(A11yTree.elements(window).first { $0.id == id }, id)
        XCTAssertFalse(node.isButton)
        XCTAssertEqual(node.label, text)
        XCTAssertTrue(node.frame.intersects(window.bounds), id)
    }

    /// 真实滚动到底触发下一页。请求发出即停止跟随，不能在新页追加后又自动把它推到底。
    func scrollToNext(_ page: OrderVisualHost) async throws {
        let window = try XCTUnwrap(page.window)
        let scroll = try XCTUnwrap(OrderListVisualReviewR2Tests.listScrollView(in: window))
        let start = scroll.contentOffset.y
        let count = calls.count
        await waitUntil("滚动到列表末尾未发下一页") {
            if self.calls.count > count {
                return true
            }
            let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: bottom), animated: false)
            window.layoutIfNeeded()
            return false
        }
        XCTAssertGreaterThan(scroll.contentOffset.y, start)
    }

    /// 优先用宿主实际挂载的刷新控件。SwiftUI 若没有暴露该 UIKit 控件，则执行 .refreshable 的 production 入口。
    func beginRefresh(_ page: OrderVisualHost, controller: OrderListController) throws -> Task<Void, Never>? {
        let window = try XCTUnwrap(page.window)
        let scroll = try XCTUnwrap(OrderListVisualReviewR2Tests.listScrollView(in: window))
        if let control = scroll.refreshControl {
            print("orders-refresh UIRefreshControl.valueChanged")
            control.beginRefreshing()
            control.sendActions(for: .valueChanged)
            return nil
        }
        print("orders-refresh OrderListController.refreshAndWait")
        return Task { @MainActor in await controller.refreshAndWait() }
    }
}

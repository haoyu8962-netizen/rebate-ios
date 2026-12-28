@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import UIKit
import XCTest

extension OrderSyncNoteTests {
    var requests: [OrderVisualStub.Recorded] {
        OrderVisualStub.orderRequests
    }

    /// 只用现成样例中的一单，取消游标，避免首屏同时触发翻页。F 是京东 9 月已结算的分享单。
    func orderPage(_ id: String) throws -> [String: Any] {
        let source = try OrderVisualData.page(id == "A" ? "list_self" : "list_share")
        let order = try XCTUnwrap(OrderVisualData.items(source).first { $0["order_id"] as? String == id })
        return OrderVisualData.change(source, ["items": [order], "next_cursor": NSNull()])
    }

    func script() throws -> OrderVisualStub.Script {
        let own = try orderPage("A")
        let shared = try orderPage("F")
        return .init(pages: ["self": .data(own), "share": .data(shared), "q:纯牛奶": .data(own)])
    }

    func open(_ script: OrderVisualStub.Script, scope: String? = nil, canvas: OrderVisualHost.Canvas = .init())
        async throws -> (OrderVisualHost, OrderListPageConfig) {
        let page = try fresh(script)
        await page.showList(canvas, scope: scope)
        return try (page, XCTUnwrap(page.orders.listConfig))
    }

    /// 就绪条件只看当前请求、控制器和宿主，不能把待验文案本身当作等候条件。
    func check(_ page: OrderVisualHost, _ name: String, shows: Bool, first: String? = "A",
               phase: OrderListPhase = .content, pending: Int = 0) async throws {
        let config = try XCTUnwrap(page.orders.listConfig)
        let shot = await page.stable { _, _ in
            let snapshot = config.controller.snapshot
            return snapshot.phase == phase && !snapshot.refreshing && config.controller.inFlight == 0
                && (config.pendingTrack?.inFlight ?? 0) == 0
        }
        let image = try XCTUnwrap(shot)
        let snapshot = config.controller.snapshot
        XCTAssertEqual(snapshot.phase, phase, name)
        XCTAssertEqual(snapshot.items.map(\.orderId), first.map { [$0] } ?? [], name)
        let window = try XCTUnwrap(page.window)
        let nodes = A11yTree.elements(window)
        let stops = A11yTree.stops(window).compactMap(\.accessibilityLabel)
        keep(image, name, nodes: nodes, stops: stops)
        let title = config.texts.text("pending_track_card.title")
        XCTAssertEqual(nodes.filter { $0.label == title }.count, pending, name)
        XCTAssertEqual(nodes.filter { $0.id == "pendingTrack.close" }.count, pending, name)
        assertPresence(nodes, stops, shows: shows, name: name)
        guard let first else { return }
        let card = try XCTUnwrap(nodes.first {
            $0.inside("order.card." + first) && ["order.number", "order.maskedNumber"].contains($0.id)
        }, name)
        XCTAssertTrue(card.isButton)
        XCTAssertFalse(card.label.isEmpty)
        let filter = try XCTUnwrap(nodes.first { $0.id == "orders.filter.month" }, name)
        XCTAssertLessThanOrEqual(filter.frame.maxY, card.frame.minY, name)
        if shows {
            XCTAssertEqual(config.texts.text("order_list.sync_note"), note, "BR-TEXT-14 表 C")
            try assertPosition(image, nodes, stops, between: (filter, card), name: name)
        } else if pending == 0 {
            // 即使错误地只对读屏隐藏，筛选与首单之间的深色字迹也能检出。
            let start = filter.frame.maxY + 3
            let gap = CGRect(x: card.frame.minX + 4, y: start, width: card.frame.width - 8,
                             height: max(0, card.frame.minY - start - 3))
            XCTAssertEqual(ink(image, gap), 0, "\(name) 列表前还有文字")
        }
    }

    func assertPresence(_ nodes: [A11yNode], _ stops: [String], shows: Bool, name: String) {
        let expected = shows ? [note] : []
        let match = { (label: String) in label.contains(self.note) || label.contains("order_list.sync_note") }
        XCTAssertEqual(nodes.map(\.label).filter(match), expected, "\(name) 独立读屏元素")
        XCTAssertEqual(stops.filter(match), expected, "\(name) 实际停靠点")
    }

    private func assertPosition(_ image: UIImage, _ nodes: [A11yNode], _ stops: [String],
                                between: (A11yNode, A11yNode), name: String) throws {
        let (filter, card) = between
        guard let row = nodes.first(where: { $0.label == note }) else { return } // 唯一性已单独断言
        XCTAssertFalse(row.isButton, name)
        XCTAssertFalse(row.frame.isEmpty, name)
        assertInside(row.frame, CGRect(origin: .zero, size: image.size), name)
        XCTAssertGreaterThanOrEqual(row.frame.minY, filter.frame.maxY - 0.5, name)
        XCTAssertLessThanOrEqual(row.frame.maxY, card.frame.minY + 0.5, name)
        XCTAssertGreaterThan(ink(image, row.frame), 16, "\(name) 标注区域没有可见文字")
        let before = try XCTUnwrap(stops.firstIndex(of: filter.label), name)
        let current = try XCTUnwrap(stops.firstIndex(of: note), name)
        let after = try XCTUnwrap(stops.firstIndex(of: card.label), name)
        XCTAssertLessThan(before, current, name)
        XCTAssertLessThan(current, after, name)
    }

    private func ink(_ image: UIImage, _ rect: CGRect) -> Int {
        let canvas = ProductVisualPixels.RGB(CouliColor.backgroundCanvas, dark: false)
        return ProductVisualPixels(image).count(in: rect) { !$0.near(canvas, tolerance: 60) }
    }

    private func keep(_ image: UIImage, _ name: String, nodes: [A11yNode], stops: [String]) {
        let rows = nodes.map { "\($0) \($0.frame)" }
        let text = [requests.map(\.line), stops, rows].map { $0.joined(separator: "\n") }.joined(separator: "\n\n")
        let screen = XCTAttachment(image: image, quality: .original)
        screen.name = name
        let trace = XCTAttachment(string: text)
        trace.name = name + "-orders-and-stops"
        for evidence in [screen, trace] {
            evidence.lifetime = .keepAlways
            add(evidence)
        }
    }
}

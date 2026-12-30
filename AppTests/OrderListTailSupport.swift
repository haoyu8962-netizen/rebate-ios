@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import UIKit
import XCTest

extension OrderListTailTests {
    var listRequests: [OrderVisualStub.Recorded] {
        OrderVisualStub.orderRequests
    }

    func request(keyword: String? = nil, after: String? = nil) -> OrderVisualStub.Recorded {
        var query = ["scope": "self"]
        query["q"] = keyword
        query["cursor"] = after
        return .init(method: "GET", path: "/v1/orders", query: query)
    }

    /// 让首屏远离末卡。沿用自购样例字段，只为新增行分配不同的本机编号。
    func longPage() throws -> [String: Any] {
        let first = try OrderVisualData.page("list_self")
        var items = OrderVisualData.items(first)
        let sample = try XCTUnwrap(items.first)
        for index in 10...22 {
            items.append(OrderVisualData.change(sample, [
                "order_id": "LOCAL_\(index)", "order_no": "37412345678901234\(index)",
            ]))
        }
        return OrderVisualData.change(first, ["items": items, "earliest_visible_date": date])
    }

    /// 只推动真实列表的 UIScrollView，不直接调用 loadMore。惰性列表估高修正和骨架加入后都重新对齐末尾。
    func scrollToBottom(_ page: OrderVisualHost, ready: @escaping () -> Bool) async throws -> UIImage {
        let window = try XCTUnwrap(page.window)
        let scroll = try XCTUnwrap(OrderListVisualReviewR2Tests.listScrollView(in: window))
        let start = scroll.contentOffset.y
        let image = await page.stable { _, _ in
            let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            if abs(bottom - scroll.contentOffset.y) > 0.5 {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: bottom), animated: false)
                window.layoutIfNeeded()
                return false
            }
            return ready()
        }
        XCTAssertGreaterThan(scroll.contentOffset.y, start)
        XCTAssertTrue(ready())
        return try XCTUnwrap(image)
    }

    @discardableResult
    func capture(_ page: OrderVisualHost, image: UIImage, name: String) throws -> [A11yNode] {
        let window = try XCTUnwrap(page.window)
        let nodes = A11yTree.elements(window)
        let stops = A11yTree.stops(window).compactMap(\.accessibilityLabel)
        let requests = OrderVisualStub.requests.map(\.line)
        let report = [requests.joined(separator: "\n"), stops.joined(separator: "\n"), A11yTree.dump(nodes)]
        let screen = XCTAttachment(image: image, quality: .original)
        screen.name = name
        screen.lifetime = .keepAlways
        add(screen)
        let evidence = XCTAttachment(string: report.joined(separator: "\n\n"))
        evidence.name = name + "-requests-and-a11y"
        evidence.lifetime = .keepAlways
        add(evidence)
        XCTAssertFalse(stops.isEmpty)
        if nodes.contains(where: { ["orders.end", "orders.searchFound"].contains($0.id) }) {
            let pixels = ProductVisualPixels(image)
            let canvas = ProductVisualPixels.RGB(CouliColor.backgroundCanvas, dark: false)
            let screen = CGRect(origin: .zero, size: image.size)
            for node in nodes where ["orders.end", "orders.searchFound", "orders.historyHint"].contains(node.id) {
                assertInside(node.frame, screen, node.id)
                XCTAssertGreaterThan(pixels.count(in: node.frame) { !$0.near(canvas, tolerance: 24) }, 0,
                                     "列表尾应有实际文字墨迹 \(node.id)")
            }
        }
        XCTAssertTrue(listRequests.allSatisfy { $0.method == "GET" && $0.path == "/v1/orders" })
        XCTAssertFalse(nodes.contains { $0.id == "orders.loadMoreHint" && !$0.label.isEmpty })
        XCTAssertFalse((stops + nodes.map(\.label)).contains {
            $0.contains("上拉加载更多") || $0.contains("继续加载")
        })
        return nodes
    }

    func assertNotFinished(_ nodes: [A11yNode]) {
        XCTAssertFalse(nodes.contains { ["orders.end", "orders.searchFound"].contains($0.id) })
        XCTAssertFalse(nodes.contains { $0.label == "没有更多了" || self.spokenCount($0.label) })
    }

    private func spokenCount(_ label: String) -> Bool {
        label.contains("找到") && label.contains("笔订单")
    }

    private func one(_ id: String, in nodes: [A11yNode]) throws -> A11yNode {
        let matching = nodes.filter { $0.id == id }
        return try XCTUnwrap(matching.count == 1 ? matching.first : nil, "\(id) 期望唯一，实际 \(matching.count)")
    }

    private func card(_ id: String, in nodes: [A11yNode]) throws -> A11yNode {
        let targets = nodes.filter {
            $0.inside("order.card.\(id)") && ["order.number", "order.maskedNumber"].contains($0.id)
        }
        let row = try XCTUnwrap(targets.count == 1 ? targets.first : nil, "缺失或重复的订单 \(id)")
        XCTAssertTrue(row.isButton)
        XCTAssertFalse(row.label.isEmpty)
        return row
    }

    func assertCardOrder(_ nodes: [A11yNode], expected: [String]) throws {
        let rows = try expected.map { try card($0, in: nodes) }
        XCTAssertEqual(nodes.filter { ["order.number", "order.maskedNumber"].contains($0.id) }.count, expected.count)
        for (previous, next) in zip(rows, rows.dropFirst()) {
            XCTAssertLessThanOrEqual(previous.frame.maxY, next.frame.minY)
        }
    }

    @discardableResult
    func assertRange(_ nodes: [A11yNode], config: OrderListPageConfig) throws -> A11yNode {
        let hint = try one("orders.historyHint", in: nodes)
        let display = CouliFormat.dateOnly(isoDate: date, nowEpochMillis: config.now())
        XCTAssertEqual(hint.label, config.texts.format("order_list.history_hint", ["date": display]))
        XCTAssertTrue(hint.label.contains(display))
        return hint
    }

    func assertFinal(_ nodes: [A11yNode], count: Int?, lastID: String, config: OrderListPageConfig,
                     range: Bool) throws {
        let last = try card(lastID, in: nodes)
        let tail = try one(count == nil ? "orders.end" : "orders.searchFound", in: nodes)
        let expected = count.map { "找到 \($0) 笔订单" } ?? "没有更多了"
        let outcomes = nodes.filter { $0.label == "没有更多了" || self.spokenCount($0.label) }
        XCTAssertEqual(outcomes.map(\.label), [expected])
        XCTAssertEqual(tail.label, expected)
        XCTAssertFalse(tail.isButton)
        XCTAssertGreaterThanOrEqual(tail.frame.minY, last.frame.maxY)
        XCTAssertFalse(nodes
            .contains { ["orders.loadingMore", "orders.pageError", "orders.pageRetry"].contains($0.id) })
        if range {
            let hint = try assertRange(nodes, config: config)
            XCTAssertGreaterThanOrEqual(hint.frame.minY, tail.frame.maxY)
            let order = nodes.filter { $0.id == tail.id || $0.id == hint.id }
            XCTAssertEqual(order.map(\.id), [tail.id, hint.id])
        } else {
            XCTAssertFalse(nodes.contains { $0.id == "orders.historyHint" })
        }
    }

    func focusedRetry(_ nodes: [A11yNode], focus: A11yProbes, texts: any OrderTexts) async throws -> A11yNode {
        let error = try one("orders.pageError", in: nodes)
        let retry = try one("orders.pageRetry", in: nodes)
        XCTAssertTrue(error.label.contains(texts.text("state.load_failed.title")))
        XCTAssertTrue(error.label.contains(String(OrderVisualData.traceId.suffix(6))))
        XCTAssertFalse(error.label.contains(OrderVisualData.traceId))
        XCTAssertTrue(retry.isButton)
        XCTAssertEqual(retry.label, texts.text("state.retry"))
        XCTAssertFalse(retry.traits.contains(.notEnabled))
        let last = try card("J", in: nodes)
        XCTAssertGreaterThanOrEqual(error.frame.minY, last.frame.maxY)
        XCTAssertGreaterThanOrEqual(retry.frame.minY, error.frame.maxY)
        let announcement = await A11yAudit.waitAnnouncement(containing: error.label)
        let post = try XCTUnwrap(announcement)
        XCTAssertFalse(post.queued)
        A11yAudit.finishAnnouncement(post.text ?? error.label)
        await waitUntil("翻页错误播完后焦点回到重试", timeout: 9.5) {
            focus.focused.contains("orders.pageRetry")
        }
        return retry
    }

    func assertSkeleton(_ page: OrderVisualHost, image: UIImage, nodes: [A11yNode], lastID: String) throws {
        let config = try XCTUnwrap(page.orders.listConfig)
        let last = try card(lastID, in: nodes)
        let loading = try one("orders.loadingMore", in: nodes)
        let range = try assertRange(nodes, config: config)
        let name = config.texts.text("state.loading")
        XCTAssertFalse(name.isEmpty)
        XCTAssertEqual(loading.label, name)
        XCTAssertFalse(loading.isButton)
        let stops = try A11yTree.stops(XCTUnwrap(page.window))
        XCTAssertEqual(stops.filter { $0.accessibilityLabel == name }.count, 1)
        XCTAssertFalse(nodes.contains { ["orders.loading", "orders.pageError", "orders.pageRetry"].contains($0.id) })
        let prefix = "orders.skeleton.more."
        let cards = page.probes.ids(prefix: "orders.skeleton.").filter { $0.hasSuffix(".card") }
        XCTAssertEqual(cards, [prefix + "card"])
        let placeholder = try rect(prefix + "card")
        let screen = CGRect(origin: .zero, size: image.size)
        assertInside(placeholder, screen, "卡片骨架在末屏完整显示")
        XCTAssertLessThanOrEqual(last.frame.maxY, placeholder.minY)
        XCTAssertLessThanOrEqual(placeholder.maxY, range.frame.minY)
        XCTAssertTrue(loading.frame.intersects(placeholder))
        let gap = range.frame.minY - last.frame.maxY
        XCTAssertLessThan(gap, placeholder.height * 2, "末卡与范围提示之间只应有一张骨架")
        try assertSkeletonInk(image, prefix: prefix, placeholder: placeholder,
                              band: CGRect(x: 0, y: last.frame.maxY, width: image.size.width, height: gap))
    }

    /// 骨架的各块必须实际绘出。整段检查普通文字墨迹，识别出来的加载提示也独立判错。
    private func assertSkeletonInk(_ image: UIImage, prefix: String, placeholder: CGRect, band: CGRect) throws {
        let pixels = ProductVisualPixels(image)
        let block = ProductVisualPixels.RGB(CouliColor.backgroundMuted, dark: false)
        for suffix in ["badge", "time", "image", "line1", "line2", "amount1"] {
            let part = try rect(prefix + suffix)
            assertInside(part, placeholder, suffix)
            XCTAssertTrue(pixels.color(at: CGPoint(x: part.midX, y: part.midY)).near(block, tolerance: 8), suffix)
        }
        let text = ProductVisualPixels.RGB(CouliColor.textSecondary, dark: false)
        let primary = ProductVisualPixels.RGB(CouliColor.textPrimary, dark: false)
        let ink = pixels.count(in: band.insetBy(dx: 2, dy: 1)) {
            $0.near(text, tolerance: 16) || $0.near(primary, tolerance: 16)
        }
        XCTAssertEqual(ink, 0, "state.loading 只能作为骨架的读屏名称")
        let glyphs = CardTextReader.lines(image, region: band).joined().filter { !$0.isWhitespace }
        XCTAssertFalse(glyphs.contains("加载中") || glyphs.contains("继续加载") || glyphs.contains("上拉加载更多"))
    }
}

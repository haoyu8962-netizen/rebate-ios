@testable import Couli
import OrderCore
import Orders
import Router
import SwiftUI
import UIKit
import XCTest

extension OrderHelpEntryTests {
    enum Position: String {
        case title = "orders.findEntry"
        case pinned = "orders.findPinned"
        case card = "pendingTrack.claim"
    }

    func track(_ platform: String, offersHelp: Bool, closed: Bool = false,
               attempt: String = "01") -> [String: Any] {
        [
            "link_id": "lnk-\(platform)", "attempt_id": "att-\(platform)-\(attempt)", "platform": platform,
            "jumped_at": "2026-10-12T09:00:00+08:00", "show_claim_entry": offersHelp, "dismissed": closed,
        ]
    }

    func mount(pinned: Bool, cards: [[String: Any]] = [], scope: String = "self",
               content: Bool = false) async throws -> OrderVisualHost {
        try A11yTree.enable(self)
        let first = content ? try OrderVisualData.page("list_self") : OrderVisualStub.emptyPage
        let data = OrderVisualData.change(first, ["claim_entry_pinned": pinned, "next_cursor": NSNull()])
        let share = OrderVisualData.change(OrderVisualStub.emptyPage, ["claim_entry_pinned": true])
        let script = OrderVisualStub.Script(
            pages: ["self": .data(data), "share": .data(share), "q:茶杯": .data(data)],
            pendingTracks: cards
        )
        let page = try fresh(script)
        await page.showList(.init(width: 390, height: 1550), scope: scope)
        await waitUntil("订单列表没有完成首次加载") {
            page.orders.listConfig?.controller.snapshot.phase == (content ? .content : .empty)
                && (scope == "share" || OrderVisualStub.requests.contains { $0.path == "/v1/orders/pending-tracks" })
        }
        return page
    }

    func service(_ page: OrderVisualHost) throws -> PendingTrackService {
        try XCTUnwrap(page.orders.listConfig?.pendingTrack)
    }

    /// 先等生产执行器稳定，不拿“已经去重”当成画面就绪条件。
    @discardableResult
    func check(_ page: OrderVisualHost, _ position: Position, cards: [String],
               scope: String = "self", phase: OrderListPhase = .empty,
               file: StaticString = #filePath, line: UInt = #line) async throws -> A11yNode {
        let pending = try service(page)
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        let image = await page.stable(file: file, line: line) { _, _ in
            controller.snapshot.query.scope == scope && controller.snapshot.phase == phase && pending.inFlight == 0
                && pending.state.busy.isEmpty && (scope == "share" || pending.state.cards.count == cards.count)
        }
        XCTAssertNotNil(image, file: file, line: line)
        let window = try XCTUnwrap(page.window)
        let nodes = A11yTree.nodes(window)
        let elements = nodes.filter(\.isElement)
        let buttons = elements.filter(\.isButton)
        let help = buttons.filter { $0.label == "订单帮助" }
        let message = A11yTree.dump(elements)
        XCTAssertEqual(help.count, 1, message, file: file, line: line)
        let ids = [Position.title, .pinned, .card].map(\.rawValue)
        XCTAssertEqual(buttons.filter { ids.contains($0.id) }.map(\.id), [position.rawValue],
                       message, file: file, line: line)
        XCTAssertFalse(elements.contains { $0.label.contains("找回") || $0.label.contains("未跟单") },
                       message, file: file, line: line)
        XCTAssertEqual(page.probes["orders.findEntry"] != nil, position == .title, file: file, line: line)
        XCTAssertEqual(page.probes["orders.findPinned"] != nil, position == .pinned, file: file, line: line)
        let close = buttons.filter { $0.id == "pendingTrack.close" }
        XCTAssertEqual(close.count, cards.count, message, file: file, line: line)
        for platform in cards {
            XCTAssertEqual(close.filter { $0.inside("pendingTrack.card." + platform) }.count, 1,
                           message, file: file, line: line)
        }
        let actual = try XCTUnwrap(help.first { $0.id == position.rawValue }, message, file: file, line: line)
        XCTAssertFalse(actual.traits.contains(.notEnabled), file: file, line: line)
        XCTAssertTrue(window.bounds.intersects(actual.frame), file: file, line: line)
        if position == .card {
            let eligible = pending.state.cards
                .filter { $0.claimEntry && actual.inside("pendingTrack.card." + $0.platform) }
            XCTAssertEqual(eligible.count, 1, "只能把入口放在服务端允许的卡里", file: file, line: line)
        }
        return actual
    }

    func dismiss(_ platform: String, in page: OrderVisualHost) async throws {
        let pending = try service(page)
        let buttons = try A11yTree.elements(XCTUnwrap(page.window)).filter {
            $0.id == "pendingTrack.close" && $0.inside("pendingTrack.card." + platform) && $0.isButton
        }
        let close = try XCTUnwrap(buttons.count == 1 ? buttons.first : nil)
        let previous = OrderVisualStub.requests.count
        XCTAssertTrue(A11yTree.activate(close))
        await waitUntil("被关闭平台的卡没有移除") {
            pending.inFlight == 0 && !pending.state.cards.contains { $0.platform == platform }
        }
        let posts = OrderVisualStub.requests.dropFirst(previous).filter { $0.method == "POST" }
        XCTAssertEqual(posts.map(\.path), ["/v1/orders/pending-tracks/lnk-\(platform)/dismiss"])
    }

    func followHelp(_ entry: A11yNode, on page: OrderVisualHost) throws {
        XCTAssertEqual(AppOrderRoutes.help, "Help", "不能依赖旧找回路由的兼容重定向")
        let router = page.fixture.routing.router
        let before = router.path.count
        XCTAssertTrue(A11yTree.activate(entry))
        XCTAssertEqual(router.path.count, before + 1)
        let top = try XCTUnwrap(router.path.last)
        XCTAssertEqual(top.route, "Help")
        XCTAssertEqual(top.params, [:])
        XCTAssertFalse(OrderVisualStub.requests.contains { $0.path.hasPrefix("/v1/orders/claims") })
    }
}

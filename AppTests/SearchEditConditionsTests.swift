@testable import Couli
import ProductSearch
import Search
import SwiftUI
import UIKit
import XCTest

/// 在与价格焦点相同的真实搜索页上进入原生输入态。系统取消与显式点搜索共用相同的起点。
extension SearchStableFilterRowTests {
    func testCancellingSystemSearchRestoresTheFilteredJDPageAndScrollPosition() async throws {
        let host = try await open(.large)
        defer { host.close() }
        try await prepareJDResults(host)
        let list = try await host.checkRow()
        list.contentOffset.y += 76
        await host.canvas.pump()
        let offset = list.contentOffset.y + list.adjustedContentInset.top
        XCTAssertGreaterThan(offset, 44)
        let conditions = host.snapshot.conditions
        let round = host.snapshot.queryRound
        let shown = try XCTUnwrap(host.snapshot.shownSeq)
        let history = host.page.history.keywords
        let search = try await editResults(host, draft: "未提交的测试词")
        // 系统按钮同时结束编辑与搜索呈现。只设置 isActive 可能在打开转场内被忽略。
        let ready = await host.canvas.wait { _ in
            search.isActive && search.searchBar.searchTextField.isFirstResponder &&
                !search.isBeingPresented && search.transitionCoordinator == nil &&
                !self.searchCancellationButtons(host).isEmpty
        }
        XCTAssertTrue(ready, A11yTree.dump(A11yTree.elements(host.canvas.root)))
        let buttons = searchCancellationButtons(host)
        XCTAssertEqual(buttons.count, 1, A11yTree.dump(buttons))
        let cancel = try XCTUnwrap(buttons.first)
        XCTAssertFalse(cancel.traits.contains(.notEnabled))
        let control = try cancellationControl(cancel, in: host.canvas.window)
        XCTAssertTrue(control.isEnabled && control.isUserInteractionEnabled)
        XCTAssertTrue(control.window === host.canvas.window)
        let events = control.allControlEvents
        let primaryOnly = !events.contains(.touchUpInside) && events.contains(.primaryActionTriggered)
        control.sendActions(for: primaryOnly ? .primaryActionTriggered : .touchUpInside)
        let returned = await host.canvas.wait { nodes in
            !search.isActive && !search.searchBar.searchTextField.isFirstResponder &&
                search.searchBar.searchTextField.text == conditions.keyword && host.page.input == conditions.keyword &&
                nodes.contains { $0.id == SearchStableFilterHost.price && $0.isElement }
        }
        XCTAssertTrue(returned, A11yTree.dump(A11yTree.nodes(host.canvas.root)))
        await host.canvas.pump()
        XCTAssertEqual(host.requests.count, 4)
        XCTAssertEqual(host.snapshot.shownSeq, shown)
        XCTAssertEqual(host.snapshot.queryRound, round)
        XCTAssertEqual(host.snapshot.phase, .content)
        XCTAssertEqual(host.snapshot.conditions, conditions)
        XCTAssertEqual(host.page.history.keywords, history)
        XCTAssertEqual(host.page.input, conditions.keyword)
        XCTAssertEqual(search.searchBar.searchTextField.text, conditions.keyword)
        XCTAssertTrue(list.window === host.canvas.window)
        XCTAssertEqual(list.contentOffset.y + list.adjustedContentInset.top, offset, accuracy: 2)
        XCTAssertTrue(try host.button(SearchStableFilterHost.price).traits.contains(.selected))
    }

    func testSubmittingEditedResultsUsesOnlyTheNewWordJDAndDefaultSortFromTheFirstRequest() async throws {
        let host = try await open(.large)
        defer { host.close() }
        try await prepareJDResults(host)
        let round = host.snapshot.queryRound
        let draft = "新的旅行包"
        let search = try await editResults(host, draft: draft)
        script.on("GET " + SearchStableFilterHost.path, .hold)
        let submit = try host.button("search.submit")
        XCTAssertTrue(A11yTree.activate(submit))
        let pending = await host.canvas.wait { _ in
            guard let first = host.requests.last, host.requests.count == 5 else { return false }
            return WalletStubProtocol.heldIds.contains(first.id) && host.snapshot.phase == .loading
        }
        XCTAssertTrue(pending)
        let first = try XCTUnwrap(host.requests.dropFirst(4).first)
        var url = URLComponents()
        url.percentEncodedQuery = first.query
        let query = try XCTUnwrap(url.queryItems)
        XCTAssertEqual(query.count, 3, first.query)
        XCTAssertTrue(query.contains(URLQueryItem(name: "q", value: draft)))
        XCTAssertTrue(query.contains(URLQueryItem(name: "platform", value: "jd")))
        XCTAssertTrue(query.contains(URLQueryItem(name: "sort", value: "relevance")))
        let expected = SearchConditions(keyword: draft, platform: "jd")
        XCTAssertEqual(host.snapshot.conditions, expected)
        XCTAssertEqual(host.snapshot.queryRound, round + 1)
        WalletStubProtocol.release(first.id, with: try localJDResults())
        try await host.settle(.content, count: 5)
        await host.canvas.pump()
        XCTAssertFalse(search.isActive)
        XCTAssertEqual(host.page.input, draft)
        XCTAssertEqual(host.page.history.keywords.first, draft)
        XCTAssertEqual(host.page.state().conditions, expected)
        XCTAssertEqual(host.requests.count, 5)
        XCTAssertFalse(try host.button(SearchStableFilterHost.price).traits.contains(.selected))
        XCTAssertEqual(try host.button(SearchStableFilterHost.sort).label,
                       host.page.texts.text(SearchKeys.sort("relevance")))
    }

    private func prepareJDResults(_ host: SearchStableFilterHost) async throws {
        script.on("GET " + SearchStableFilterHost.path, try localJDResults())
        let controller = host.page.controller
        XCTAssertTrue(controller.selectTab("jd"))
        try await host.settle(.content, count: 2)
        XCTAssertTrue(controller.selectSort("final_price_asc"))
        try await host.settle(.content, count: 3)
        XCTAssertTrue(controller.setFilters(hasCoupon: true, minFen: 1000, maxFen: 5000))
        try await host.settle(.content, count: 4)
        XCTAssertEqual(host.snapshot.conditions, SearchConditions(
            keyword: "旅行杯", platform: "jd", sort: "final_price_asc", hasCoupon: true,
            priceMinFen: 1000, priceMaxFen: 5000
        ))
        XCTAssertTrue(try host.button(SearchStableFilterHost.price).traits.contains(.selected))
    }

    /// 取本地有券卡的合法金额、报价与平台，每张单独标识，内容足以实际滚动。
    private func localJDResults() throws -> WalletStubProtocol.Reply {
        let card = try XCTUnwrap(DebugFakeSearch.first("jd").first)
        let items = (0..<6).map { index in
            var item = card
            item["product_key"] = "jd:sample\(index)"
            item["item_ref"] = "sample-ref-\(index)"
            item["image"] = NSNull()
            return item
        }
        let data: [String: Any] = [
            "items": items, "fallback_items": [], "next_cursor": NSNull(), "has_more": false,
        ]
        return .envelope(code: 0, data: DebugFakeSearch.json(data), headers: [:])
    }

    private func editResults(_ host: SearchStableFilterHost, draft: String) async throws -> UISearchController {
        let search = try XCTUnwrap(visibleSearch(host.canvas.window.rootViewController))
        let field = search.searchBar.searchTextField
        XCTAssertEqual(field.text, host.snapshot.keyword)
        XCTAssertTrue(field.becomeFirstResponder())
        let editing = await host.canvas.wait { nodes in
            search.isActive && field.isFirstResponder &&
                nodes.contains { $0.isElement && $0.id == "search.submit" } &&
                !nodes.contains { $0.isElement && $0.id == SearchStableFilterHost.price }
        }
        XCTAssertTrue(editing, A11yTree.dump(A11yTree.nodes(host.canvas.root)))
        host.page.input = draft
        let visible = await host.canvas.wait { _ in field.text == draft }
        XCTAssertTrue(visible)
        XCTAssertNotEqual(host.snapshot.keyword, draft)
        XCTAssertFalse(host.page.history.keywords.contains(draft))
        XCTAssertEqual(host.requests.count, 4)
        return search
    }

    /// 原生工具栏按钮可能由子节点暴露读屏标签。按真实命中点向外找接收这次点击的控件。
    private func cancellationControl(_ button: A11yNode, in window: UIWindow) throws -> UIControl {
        let center = CGPoint(x: button.frame.midX, y: button.frame.midY)
        let point = window.convert(center, from: nil as UIWindow?)
        let hit = try XCTUnwrap(window.hitTest(point, with: nil), "系统取消键没有命中视图，位置 \(point)")
        var target: UIView? = hit
        var names: [String] = []
        while let view = target {
            names.append(String(describing: type(of: view)))
            if let control = view as? UIControl {
                XCTAssertTrue(control.point(inside: control.convert(point, from: window), with: nil))
                return control
            }
            target = view.superview
        }
        return try XCTUnwrap(nil as UIControl?, "系统取消键的命中链没有控件 \(names) \(point)")
    }

    private func searchCancellationButtons(_ host: SearchStableFilterHost) -> [A11yNode] {
        A11yTree.elements(host.canvas.root).filter { node in
            node.isButton && ["关闭", "取消"].contains(node.label) && host.canvas.window.bounds.intersects(node.frame)
        }
    }

    private func visibleSearch(_ controller: UIViewController?) -> UISearchController? {
        guard let controller else { return nil }
        if let search = controller.navigationItem.searchController, search.searchBar.window != nil {
            return search
        }
        for child in controller.children {
            if let search = visibleSearch(child) {
                return search
            }
        }
        return nil
    }
}

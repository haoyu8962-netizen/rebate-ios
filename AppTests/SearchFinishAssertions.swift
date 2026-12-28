@testable import Couli
import ProductSearch
import Router
import Search
import UIKit
import XCTest

extension SearchFinishTests {
    func verifyDismissal(_ host: Host, initial: UISearchController, stage: String) async throws {
        let window = host.canvas.window
        let root = window.rootViewController
        let finished = await host.canvas.wait { _ in
            guard let current = self.visibleSearch(root) else { return false }
            return self.searchEnded(current) && !initial.searchBar.searchTextField.isFirstResponder &&
                root?.transitionCoordinator == nil && root?.presentedViewController == nil &&
                self.trace.keyboardDismissed && current.searchBar.searchTextField.text == self.keyword &&
                host.page.input == self.keyword
        }
        let visible = visibleSearch(root)
        trace.record(stage, host: host, controller: visible, shot: true)
        XCTAssertTrue(finished, "\(stage)系统搜索、键盘或转场没有结束，或关键词没有恢复\n\(dump(host))")
        let current = try XCTUnwrap(visible, "结果页没有系统搜索栏")
        if initial !== current {
            // SwiftUI 可以替换搜索栏。旧的若仍在屏幕上，也必须完成收起。
            trace.record(stage + "原控制器", host: host, controller: initial)
            if initial.searchBar.window != nil || initial.presentingViewController != nil {
                XCTAssertTrue(searchEnded(initial))
            }
        }
        XCTAssertFalse(initial.searchBar.searchTextField.isFirstResponder)
        XCTAssertFalse(current.isActive)
        XCTAssertFalse(current.searchBar.searchTextField.isFirstResponder)
        XCTAssertFalse(current.isBeingPresented || current.isBeingDismissed)
        XCTAssertNil(current.transitionCoordinator)
        XCTAssertNil(current.presentingViewController)
        XCTAssertNil(root?.transitionCoordinator)
        XCTAssertNil(root?.presentedViewController)
        XCTAssertTrue(trace.keyboardDismissed, "系统键盘没有确认收起 show=\(trace.shown) hide=\(trace.hidden)")
        XCTAssertEqual(current.searchBar.searchTextField.text, keyword)
        XCTAssertEqual(host.page.input, keyword)
        XCTAssertEqual(host.page.history.keywords.first, keyword)
        XCTAssertTrue(UIView.areAnimationsEnabled)
        try verifyQuery(host)
    }

    private func searchEnded(_ search: UISearchController) -> Bool {
        !search.isActive && !search.searchBar.searchTextField.isFirstResponder &&
            !search.isBeingPresented && !search.isBeingDismissed &&
            search.transitionCoordinator == nil && search.presentingViewController == nil
    }

    private func verifyQuery(_ host: Host) throws {
        XCTAssertEqual(host.requests.count, 1)
        XCTAssertEqual(host.snapshot.queryRound, 1)
        let expected = SearchConditions(keyword: keyword, platform: "taobao")
        XCTAssertEqual(host.snapshot.conditions, expected)
        XCTAssertEqual(host.page.state().conditions, expected)
        let request = try XCTUnwrap(host.requests.first)
        var url = URLComponents()
        url.percentEncodedQuery = request.query
        let items = try XCTUnwrap(url.queryItems)
        XCTAssertEqual(items.count, 3, request.query)
        XCTAssertTrue(items.contains(URLQueryItem(name: "q", value: keyword)))
        XCTAssertTrue(items.contains(URLQueryItem(name: "platform", value: expected.platform)))
        XCTAssertTrue(items.contains(URLQueryItem(name: "sort", value: expected.sort)))
    }

    func checkPriceAndProduct(_ host: Host, initial: UISearchController) async throws {
        let window = host.canvas.window
        let root = window.rootViewController
        let price = try host.button(Host.price)
        XCTAssertFalse(price.traits.contains(.selected))
        let first = try firstCard(host)
        XCTAssertTrue(window.bounds.intersects(first.frame))
        try await host.presentPrice()
        let opened = await host.canvas.wait { nodes in
            guard let sheet = root?.presentedViewController else { return false }
            return sheet.viewIfLoaded?.window === window && !sheet.isBeingPresented &&
                sheet.transitionCoordinator == nil && nodes.contains { $0.id == "search.price.min" } &&
                nodes.contains { $0.id == "search.price.max" } && nodes.contains { $0.id == "search.price.confirm" }
        }
        trace.record("打开价格区间", host: host, controller: visibleSearch(root), shot: true)
        XCTAssertTrue(opened, dump(host))
        XCTAssertTrue(host.page.state().priceSheetOpen)
        XCTAssertFalse(initial.searchBar.searchTextField.isFirstResponder)
        XCTAssertEqual(host.requests.count, 1)
        let lower = try XCTUnwrap(A11yTree.node("search.price.min", in: host.canvas.root))
        XCTAssertTrue(A11yTree.escape(from: lower.object))
        let closed = await host.canvas.wait { nodes in
            !host.page.showsPriceSheet && root?.presentedViewController == nil &&
                !nodes.contains { $0.id == "search.price.confirm" } &&
                nodes.contains { $0.id == Host.price && $0.isElement }
        }
        XCTAssertTrue(closed, dump(host))
        try await verifyDismissal(host, initial: initial, stage: "关闭价格区间后")
        XCTAssertFalse(try host.button(Host.price).traits.contains(.selected))
        try await activateCard(host)
    }

    private func firstCard(_ host: Host) throws -> A11yNode {
        let title = try XCTUnwrap(host.snapshot.items.first?["title"] as? String)
        let buttons = A11yTree.elements(host.canvas.root).filter {
            $0.isButton && $0.inside("search.card.0") && $0.label.contains(title)
        }
        XCTAssertEqual(buttons.count, 1, dump(host))
        let card = try XCTUnwrap(buttons.first)
        XCTAssertFalse(card.traits.contains(.notEnabled))
        return card
    }

    private func activateCard(_ host: Host) async throws {
        let key = try XCTUnwrap(host.snapshot.items.first?["product_key"] as? String)
        let card = try firstCard(host)
        let before = host.app.router.path.count
        XCTAssertTrue(A11yTree.activate(card))
        let pushed = await host.canvas.wait { _ in
            host.app.router.path.last?.route == "ProductDetail"
        }
        XCTAssertTrue(pushed, dump(host))
        XCTAssertEqual(host.app.router.path.count, before + 1)
        XCTAssertEqual(host.app.router.path.last?.params["product_key"]?.stringValue, key)
        XCTAssertEqual(host.requests.count, 1)
        XCTAssertEqual(host.snapshot.queryRound, 1)
    }
}

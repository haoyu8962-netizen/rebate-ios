@testable import Couli
import DesignSystem
import Foundation
import ProductSearch
import Router
import Search
import SwiftUI
import UIKit
import XCTest

/// 翻页错误仍属于原查询。覆盖层获焦后，旧播报和延迟任务都不能再把人带回列表底部。
@MainActor
final class SearchObscuredTests: MeTestCase {
    typealias Tail = SearchTailHarness

    private weak var editingSearch: UISearchController?

    private enum Cover {
        case info, price, input
    }

    func testFailureWhileDisclaimerIsOpenDoesNotInterruptOrMoveFocus() async throws {
        try await failureBehind(.info)
    }

    func testFailureWhilePriceSheetIsOpenDoesNotInterruptOrMoveFocus() async throws {
        try await failureBehind(.price)
    }

    func testFailureDuringNativeEditingDoesNotInterruptOrMoveFocus() async throws {
        try await failureBehind(.input)
    }

    func testOpeningThenClosingDisclaimerRetiresPendingAnnouncement() async throws {
        try await coverPending(.info)
    }

    func testOpeningThenClosingPriceSheetRetiresPendingAnnouncement() async throws {
        try await coverPending(.price)
    }

    func testStartingThenEndingNativeEditingRetiresPendingAnnouncement() async throws {
        try await coverPending(.input)
    }

    func testOldTimeoutCannotTakeFocusBackAfterClosingThePriceSheet() async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try await screen.beginPaging()
        try await screen.failPage()
        A11yPostTap.clear()
        try await present(.price, on: screen)
        try await dismiss(.price, on: screen)
        // 生产的兜底是 8 秒。不送完成通知，观察到它应执行之后。
        await quietWindow(8.5)
        XCTAssertEqual(screen.snapshot.loadMoreError?.code, 50001)
        assertQuiet(screen)
        try await retryAfterReturning(screen)
    }

    private func failureBehind(_ cover: Cover) async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try await screen.beginPaging()
        let route = screen.app.router.path
        let round = screen.snapshot.queryRound
        try await present(cover, on: screen)
        A11yPostTap.clear()
        try screen.release(2, with: .envelope(code: 50001, data: "{}", headers: [:]))
        await waitUntil("需先确认后台翻页已经失败") { screen.snapshot.loadMoreError?.code == 50001 }
        await screen.canvas.pump()
        XCTAssertTrue(isOpen(cover, screen))
        XCTAssertEqual(screen.snapshot.queryRound, round)
        XCTAssertEqual(screen.snapshot.items.count, 1)
        assertQuiet(screen)
        // 即使系统送来一条内容相同的完成事件，也不存在本页应处理的等待。
        finish(Tail.failure, successful: true)
        await screen.canvas.pump(0.2)
        XCTAssertTrue(isOpen(cover, screen))
        assertQuiet(screen)
        try await dismiss(cover, on: screen)
        XCTAssertEqual(screen.app.router.path, route)
        assertQuiet(screen)
        try await retryAfterReturning(screen)
    }

    private func coverPending(_ cover: Cover) async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try await screen.beginPaging()
        try await screen.failPage()
        let route = screen.app.router.path
        let round = screen.snapshot.queryRound
        A11yPostTap.clear()
        try await present(cover, on: screen)
        try await dismiss(cover, on: screen)
        XCTAssertEqual(screen.app.router.path, route)
        XCTAssertEqual(screen.snapshot.queryRound, round)
        XCTAssertEqual(screen.snapshot.loadMoreError?.code, 50001)
        assertQuiet(screen)
        finish(Tail.failure, successful: true)
        await screen.canvas.pump()
        assertQuiet(screen)
        try await retryAfterReturning(screen)
    }

    private func retryAfterReturning(_ screen: Tail) async throws {
        XCTAssertEqual(screen.visits.count, 2)
        XCTAssertEqual(screen.snapshot.phase, .content)
        XCTAssertEqual(try screen.element("search.loadMoreError").label, Tail.failure)
        let button = try screen.element(Tail.focusID)
        guard button.isButton, button.label == "重试", !button.traits.contains(.notEnabled) else {
            return XCTFail("返回结果后仍应能主动重试")
        }
        XCTAssertTrue(A11yTree.activate(button))
        await screen.held(3)
        XCTAssertEqual(try screen.query(3), try screen.query(2))
        try screen.release(3, with: Tail.results([2]))
        try await screen.assertEnd([1, 2], count: 3)
        XCTAssertTrue(screen.retryFocusRequests.isEmpty)
    }

    private func assertQuiet(_ screen: Tail, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(A11yPostTap.announcements.contains { event in
            let text = event.text ?? ""
            return text.contains("6789ab") || text.contains("加载失败")
        }, "不应打断当前操作，实际播报 \(A11yPostTap.announcements)", file: file, line: line)
        XCTAssertTrue(screen.retryFocusRequests.isEmpty, "错误的焦点请求 \(screen.probe.focused)", file: file, line: line)
    }

    private func present(_ cover: Cover, on screen: Tail) async throws {
        switch cover {
        case .info:
            let info = screen.page.texts.text(ProductCardKeys.disclaimerButton)
            XCTAssertFalse(info.isEmpty)
            let candidates = screen.nodes.filter {
                $0.inside("search.card.0") && $0.isElement && $0.isButton && $0.label == info
            }
            let button = try XCTUnwrap(candidates.count == 1 && !info.isEmpty ? candidates.first : nil,
                                       A11yTree.dump(screen.nodes))
            XCTAssertTrue(A11yTree.activate(button))
        case .price:
            let candidates = screen.nodes.filter {
                $0.isElement && $0.isButton && ($0.id == "search.filter.price" || $0.inside("search.filter.price"))
            }
            let price = try XCTUnwrap(candidates.count == 1 ? candidates.first : nil, A11yTree.dump(screen.nodes))
            guard !price.traits.contains(.notEnabled) else { return XCTFail("价格入口不可用") }
            XCTAssertTrue(A11yTree.activate(price))
        case .input:
            let window = screen.canvas.window
            let search = try XCTUnwrap(visibleSearch(window.rootViewController, in: window))
            let field = try XCTUnwrap(searchField(window))
            XCTAssertTrue(field === search.searchBar.searchTextField)
            XCTAssertEqual(field.text, Tail.keyword)
            editingSearch = search
            XCTAssertTrue(field.becomeFirstResponder())
        }
        let ready = await screen.canvas.wait { _ in self.isOpen(cover, screen) }
        XCTAssertTrue(ready, "先确认进入半屏或原生编辑\n" + A11yTree.dump(screen.nodes))
        await screen.canvas.pump(0.35)
        XCTAssertTrue(isOpen(cover, screen))
    }

    private func isOpen(_ cover: Cover, _ screen: Tail) -> Bool {
        switch cover {
        case .info:
            let title = screen.page.texts.text(SearchKeys.disclaimerTitle)
            return screen.nodes.contains { $0.isElement && $0.isHeader && $0.label == title }
        case .price:
            return screen.page.showsPriceSheet && screen.nodes.contains { $0.id == "search.price.min" }
        case .input:
            guard let search = editingSearch, search.isActive,
                  let field = searchField(screen.canvas.window, focused: true),
                  search.searchBar.searchTextField === field else { return false }
            let nodes = screen.nodes
            return nodes.contains { $0.isElement && $0.id == "search.submit" } &&
                !nodes.contains { $0.isElement && $0.id == "search.filter.price" }
        }
    }

    private func dismiss(_ cover: Cover, on screen: Tail) async throws {
        switch cover {
        case .info:
            let title = screen.page.texts.text(SearchKeys.disclaimerTitle)
            let heading = try XCTUnwrap(screen.nodes.first { $0.isHeader && $0.label == title })
            XCTAssertTrue(A11yTree.escape(from: heading.object))
        case .price:
            let field = try XCTUnwrap(screen.nodes.first { $0.id == "search.price.min" })
            XCTAssertTrue(A11yTree.escape(from: field.object))
        case .input:
            let field = try XCTUnwrap(searchField(screen.canvas.window, focused: true))
            XCTAssertTrue(field.isFirstResponder)
            let search = try XCTUnwrap(editingSearch)
            XCTAssertTrue(field === search.searchBar.searchTextField)
            try await cancelEditing(search, on: screen)
        }
        let ready = await screen.canvas.wait { nodes in
            let returned = cover != .price || screen.probe.focused.contains("search.filter.price")
            return returned && !self.isOpen(cover, screen) && nodes.contains { $0.id == Tail.focusID && $0.isButton }
        }
        XCTAssertTrue(ready, A11yTree.dump(screen.nodes))
        await screen.canvas.pump(0.4)
        if cover == .price {
            XCTAssertFalse(screen.page.showsPriceSheet)
            XCTAssertTrue(screen.probe.focused.contains("search.filter.price"), "价格半屏要把焦点还给价格入口")
        }
        XCTAssertEqual(screen.page.input, Tail.keyword)
    }

    private func searchField(_ view: UIView, focused: Bool = false) -> UISearchTextField? {
        if let field = view as? UISearchTextField, field.window != nil, !field.isHidden,
           !focused || field.isFirstResponder {
            return field
        }
        for child in view.subviews {
            if let field = searchField(child, focused: focused) {
                return field
            }
        }
        return nil
    }

    /// 按系统通知协议合成一次结束事件。这里核对的是本应用的焦点请求，不能替代真机 VoiceOver。
    func finish(_ text: String, successful: Bool) {
        NotificationCenter.default.post(
            name: UIAccessibility.announcementDidFinishNotification, object: nil,
            userInfo: [UIAccessibility.announcementStringValueUserInfoKey: text,
                       UIAccessibility.announcementWasSuccessfulUserInfoKey: successful]
        )
    }
}

private extension SearchObscuredTests {
    func visibleSearch(_ controller: UIViewController?, in window: UIWindow) -> UISearchController? {
        guard let controller else { return nil }
        if let search = controller.navigationItem.searchController, search.searchBar.window === window {
            return search
        }
        for child in controller.children {
            if let search = visibleSearch(child, in: window) {
                return search
            }
        }
        return nil
    }

    /// 收起键盘不能证明退出了系统搜索。只允许点击同窗可见且唯一的关闭或取消控件。
    func cancelEditing(_ search: UISearchController, on screen: Tail) async throws {
        let field = search.searchBar.searchTextField
        let conditions = screen.snapshot.conditions
        let round = screen.snapshot.queryRound
        let ready = await screen.canvas.wait { _ in
            search.isActive && field.isFirstResponder && !search.isBeingPresented &&
                search.transitionCoordinator == nil && self.cancelButtons(screen).count == 1
        }
        guard ready else { return XCTFail(A11yTree.dump(screen.nodes)) }
        let buttons = cancelButtons(screen)
        let button = try XCTUnwrap(buttons.count == 1 ? buttons.first : nil, A11yTree.dump(buttons))
        try tapCancel(button, in: screen.canvas.window)
        let done = await screen.canvas.wait { nodes in
            !search.isActive && !field.isFirstResponder && field.text == Tail.keyword &&
                screen.page.input == Tail.keyword && nodes.contains { $0.id == "search.tabs" } &&
                nodes.contains { $0.id == "search.filter.price" && $0.isElement } &&
                nodes.contains { $0.id == Tail.focusID && $0.isElement && $0.isButton }
        }
        XCTAssertTrue(done, A11yTree.dump(screen.nodes))
        XCTAssertFalse(search.isActive)
        XCTAssertFalse(field.isFirstResponder)
        XCTAssertEqual(field.text, Tail.keyword)
        XCTAssertEqual(screen.page.input, Tail.keyword)
        XCTAssertEqual(screen.snapshot.conditions, conditions)
        XCTAssertEqual(screen.snapshot.queryRound, round)
        XCTAssertEqual(screen.visits.count, 2)
    }

    func cancelButtons(_ screen: Tail) -> [A11yNode] {
        A11yTree.elements(screen.canvas.root).filter {
            $0.isButton && ["关闭", "取消"].contains($0.label) && screen.canvas.window.bounds.intersects($0.frame)
        }
    }

    func tapCancel(_ button: A11yNode, in window: UIWindow) throws {
        guard !button.traits.contains(.notEnabled) else { return XCTFail("系统取消按钮禁用") }
        let center = CGPoint(x: button.frame.midX, y: button.frame.midY)
        let point = window.convert(center, from: nil as UIWindow?)
        var candidate: UIView? = try XCTUnwrap(window.hitTest(point, with: nil))
        while let view = candidate, !(view is UIControl) {
            candidate = view.superview
        }
        let control = try XCTUnwrap(candidate as? UIControl)
        guard control.isEnabled, control.isUserInteractionEnabled, control.window === window,
              control.point(inside: control.convert(point, from: window), with: nil) else {
            return XCTFail("无法在当前窗口点按系统取消按钮")
        }
        let events = control.allControlEvents
        let primaryOnly = !events.contains(.touchUpInside) && events.contains(.primaryActionTriggered)
        control.sendActions(for: primaryOnly ? .primaryActionTriggered : .touchUpInside)
    }
}

@testable import Couli
import ProductSearch
import Search
import UIKit
import XCTest

/// 只有系统搜索会话真正结束，已提交词、平台和价格按钮恢复，才检查错误首次可见时的反馈。
extension SearchPriceOwnershipTests {
    func edit(_ host: Host, draft: String) async throws -> UISearchController {
        let search = try XCTUnwrap(visibleSearch(host.canvas.window.rootViewController))
        let field = search.searchBar.searchTextField
        XCTAssertEqual(field.text, applied.keyword)
        XCTAssertTrue(field.becomeFirstResponder())
        let ready = await host.canvas.wait { nodes in
            search.isActive && field.isFirstResponder &&
                nodes.contains { $0.id == "search.submit" && $0.isElement } &&
                !nodes.contains { $0.id == Host.price && $0.isElement }
        }
        XCTAssertTrue(ready, A11yTree.dump(A11yTree.nodes(host.canvas.root)))
        host.page.input = draft
        let visible = await host.canvas.wait { _ in
            field.text == draft && field.isFirstResponder && search.isActive &&
                !search.isBeingPresented && search.transitionCoordinator == nil
        }
        XCTAssertTrue(visible)
        XCTAssertEqual(host.snapshot.phase, .loading)
        XCTAssertEqual(host.snapshot.conditions, applied)
        XCTAssertFalse(host.page.history.keywords.contains(draft))
        return search
    }

    func cancelEditing(_ search: UISearchController, host: Host) async throws {
        let window = host.canvas.window
        let buttons = A11yTree.elements(host.canvas.root).filter {
            $0.isButton && ["关闭", "取消"].contains($0.label) && window.bounds.intersects($0.frame)
        }
        let button = try XCTUnwrap(buttons.count == 1 ? buttons.first : nil, A11yTree.dump(buttons))
        XCTAssertFalse(button.traits.contains(.notEnabled))
        let center = CGPoint(x: button.frame.midX, y: button.frame.midY)
        let point = window.convert(center, from: nil as UIWindow?)
        var candidate: UIView? = try XCTUnwrap(window.hitTest(point, with: nil))
        while let view = candidate, !(view is UIControl) {
            candidate = view.superview
        }
        let control = try XCTUnwrap(candidate as? UIControl)
        XCTAssertTrue(control.isEnabled && control.isUserInteractionEnabled && control.window === window)
        XCTAssertTrue(control.point(inside: control.convert(point, from: window), with: nil))
        let events = control.allControlEvents
        let primaryOnly = !events.contains(.touchUpInside) && events.contains(.primaryActionTriggered)
        control.sendActions(for: primaryOnly ? .primaryActionTriggered : .touchUpInside)
        let field = search.searchBar.searchTextField
        let done = await host.canvas.wait { nodes in
            !search.isActive && !field.isFirstResponder && field.text == self.applied.keyword &&
                host.page.input == self.applied.keyword && nodes.contains { $0.id == "search.tabs" } &&
                nodes.contains { $0.id == Host.price && $0.isElement }
        }
        XCTAssertTrue(done, A11yTree.dump(A11yTree.nodes(host.canvas.root)))
        XCTAssertEqual(host.requests.count, 2)
        XCTAssertEqual(host.snapshot.queryRound, 2)
        XCTAssertEqual(host.snapshot.conditions, applied)
        XCTAssertTrue(try host.button(Host.price).traits.contains(.selected))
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

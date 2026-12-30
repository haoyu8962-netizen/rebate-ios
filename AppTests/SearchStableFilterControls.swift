import DesignSystem
import ProductSearch
import Search
import UIKit
import XCTest

extension SearchStableFilterHost {
    /// 只数 UIKit 里可实际停留的按钮，不把标题子节点算作第二个按钮。
    func button(_ id: String) throws -> A11yNode {
        let elements = A11yTree.elements(canvas.root)
        let buttons = elements.filter { $0.isButton && ($0.id == id || $0.inside(id)) }
        XCTAssertEqual(buttons.count, 1, "\(id) 应有且仅有一个可访问按钮\n\(A11yTree.dump(elements))")
        let button = try XCTUnwrap(buttons.first)
        XCTAssertFalse(button.label.isEmpty)
        XCTAssertFalse(button.traits.contains(.notEnabled), "\(id) 不能在普通搜索中被禁用")
        XCTAssertTrue(canvas.window.bounds.intersects(button.frame), "\(id) 不在窗口内 \(button.frame)")
        return button
    }

    func presentPrice() async throws {
        XCTAssertTrue(A11yTree.activate(try button(Self.price)))
        let ready = await canvas.wait { nodes in
            page.showsPriceSheet && nodes.contains { $0.id == "search.price.min" }
                && nodes.contains { $0.id == "search.price.confirm" }
        }
        XCTAssertTrue(ready, A11yTree.dump(A11yTree.nodes(canvas.root)))
        XCTAssertEqual(requests.count, 1)
    }

    func applyPrice() async throws -> Int {
        let round = snapshot.queryRound
        try await presentPrice()
        probes.clearFocus()
        let preset = try XCTUnwrap(A11yTree.node("search.price.preset.20_50", in: canvas.root))
        XCTAssertTrue(A11yTree.activate(preset))
        let selected = await canvas.wait { _ in page.priceDraftMin == "20" && page.priceDraftMax == "50" }
        XCTAssertTrue(selected)
        let confirm = try XCTUnwrap(A11yTree.node("search.price.confirm", in: canvas.root))
        XCTAssertTrue(A11yTree.activate(confirm))
        let request = try await held(after: round)
        XCTAssertTrue(requests.last?.query.contains("price_min_fen=2000") == true)
        XCTAssertTrue(requests.last?.query.contains("price_max_fen=5000") == true)
        return request
    }

    /// 选择窗口内主滚动区，排除导航栏的输入框、短小的底部口径说明和不滚动的包裹视图。
    private func mainList() throws -> UIScrollView {
        func visit(_ view: UIView) -> [UIScrollView] {
            guard !view.isHidden, view.alpha > 0.01 else { return [] }
            var found: [UIScrollView] = []
            if let list = view as? UIScrollView, list.isScrollEnabled,
               list.bounds.width > canvas.window.bounds.width / 2,
               list.bounds.height > 0,
               list.contentSize.height + list.adjustedContentInset.top + list.adjustedContentInset.bottom
               > list.bounds.height + 12 {
                found.append(list)
            }
            for child in view.subviews {
                found += visit(child)
            }
            return found
        }
        let lists = visit(canvas.window)
        return try XCTUnwrap(lists.max { $0.bounds.height < $1.bounds.height }, "没有可滚动的搜索列表")
    }

    /// 每个阶段都推动列表，再逐项核对控件的真实位移。只检查标识会把新建的同名按钮当成原按钮。
    @discardableResult
    func checkRow(original: UIScrollView? = nil) async throws -> UIScrollView {
        await canvas.pump(0.25)
        let list = try mainList()
        if scrolls, let original {
            XCTAssertTrue(original === list && original.window === canvas.window, "加载或回包时替换了结果滚动容器")
        }
        let initial = list.contentOffset
        let viewport = list.convert(list.bounds, to: canvas.window)
        let offset = initial.y + list.adjustedContentInset.top
        // 共性 17 的 topAnchor 位于列表首行内边距内。即使已调到锚点，整行仍需完整可见。
        XCTAssertGreaterThanOrEqual(offset, -1)
        XCTAssertLessThanOrEqual(offset, CouliSpacing.s4 + 1, "新查询后应回到首行")
        let keys = [Self.sort, Self.price]
        let controls = try keys.map { try button($0) }
        XCTAssertEqual(controls[0].label, page.texts.text(SearchKeys.sort(snapshot.sort)))
        for control in controls {
            if scrolls {
                XCTAssertTrue(viewport.insetBy(dx: -1, dy: -1).contains(control.frame),
                              "\(control.id) 应完整位于列表首行内 \(control.frame) \(viewport)")
            } else {
                XCTAssertLessThanOrEqual(control.frame.maxY, viewport.minY + 1, "标准字号筛选行应常驻列表上方")
            }
        }
        list.contentOffset.y += 12
        await canvas.pump(0.15)
        let moved = list.contentOffset.y - initial.y
        XCTAssertEqual(moved, 12, accuracy: 1, "必须确实滚动过，才能判断按钮归属")
        for (key, control) in zip(keys, controls) {
            let current = try button(key)
            XCTAssertEqual(control.frame.midY - current.frame.midY, scrolls ? moved : 0, accuracy: 2,
                           "\(control.id) 未按当前字号跟随正确的容器")
        }
        list.setContentOffset(initial, animated: false)
        await canvas.pump(0.12)
        return list
    }
}

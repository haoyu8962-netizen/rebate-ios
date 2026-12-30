import Foundation
import UIKit
import XCTest

/// iOS 26.5 的辅助字号下，UIMenu 只把部分月份放进读屏树。每次滑动后重新读取，不能使用上一次的行坐标。
extension OrderFilterMenu {
    func visibleMonth(_ app: XCUIApplication, id: String, title: String, mustScroll: Bool) throws -> XCUIElement {
        let target = app.descendants(matching: .any)["orders.option.\(id)"].firstMatch
        var current = try rows(app)
        func ready() -> XCUIElement? {
            guard current.contains(where: { $0.id == id && $0.fullyVisible }),
                  target.exists, target.isHittable else { return nil }
            return target
        }
        if mustScroll {
            XCTAssertTrue(current.contains { $0.fullyVisible && $0.id != "all" && $0.id > id },
                          "前提：已看到较新的月份，当前为 \(current.map(\.title))")
            XCTAssertNil(ready(), "前提：末项起初无法完整命中")
            XCTAssertFalse(target.exists && target.isHittable, "末项起初即能直接命中，不能证明发生了滚动")
        }
        var moved = false
        for _ in 0..<20 {
            if ready() != nil {
                break
            }
            try swipeMonths(app, rows: current)
            current = try advancedMonths(app, after: current, title: title)
            moved = true
        }
        let item = try XCTUnwrap(ready(), "滚动后仍不能完整命中 \(title)，现有项 \(current.map(\.title))")
        XCTAssertTrue(!mustScroll || moved, "长菜单须由真实手势滚到末项")
        if mustScroll {
            XCTAssertEqual(current.filter(\.fullyVisible).last?.id, id, "目标应为菜单末月")
        }
        return item
    }

    /// 跨按钮长按拖动会触发原生菜单的滑动选择。优先在包含中间行的系统菜单滚动容器上做普通上扫。
    /// 若系统省略容器节点，手势仍锚定在这条菜单操作上，不以订单列表或整屏为目标。
    private func swipeMonths(_ app: XCUIApplication, rows: [Row]) throws {
        let visible = rows.filter(\.fullyVisible)
        let middle = visible.count / 2
        let candidates = visible.indices.sorted { abs($0 - middle) < abs($1 - middle) }
        let anchor = try XCTUnwrap(candidates.lazy.compactMap { index -> XCUIElement? in
            let item = app.descendants(matching: .any)["orders.option.\(visible[index].id)"].firstMatch
            return item.exists && item.isHittable ? item : nil
        }.first, "月份菜单内没有可命中的上扫起点，当前为 \(rows.map(\.title))")
        let bounds = visible.reduce(CGRect.null) { $0.union($1.frame) }
        let identifier = anchor.identifier
        for type in [XCUIElement.ElementType.collectionView, .scrollView, .table, .menu] {
            let container = app.descendants(matching: type).containing(.any, identifier: identifier).firstMatch
            guard container.exists, container.isHittable else { continue }
            let frame = container.frame
            guard bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
            container.swipeUp(velocity: .slow)
            return
        }
        anchor.swipeUp(velocity: .slow)
    }

    /// 同一行上移，或较早月份首次完整进入视口才算前进。菜单消失、手势落到底下的订单列表都不能通过。
    private func advancedMonths(_ app: XCUIApplication, after before: [Row], title: String) throws -> [Row] {
        let visible = before.filter(\.fullyVisible)
        let oldest = visible.filter { $0.id != "all" }.map(\.id).min()
        var latest: [Row] = []
        let deadline = Date().addingTimeInterval(2)
        repeat {
            latest = try rows(app)
            let progressed = latest.filter(\.fullyVisible).contains { row in
                if let old = visible.first(where: { $0.id == row.id }) {
                    return row.frame.midY < old.frame.midY - 1
                }
                return row.id != "all" && (oldest.map { row.id < $0 } ?? true)
            }
            if progressed {
                return latest
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        XCTFail("月份菜单未向后滚动或已关闭，目标 \(title)，滚动前 \(visible.map(\.title))，滚动后 \(latest.map(\.title))")
        return latest
    }
}

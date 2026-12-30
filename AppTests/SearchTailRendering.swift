@testable import Couli
import DesignSystem
import Foundation
import ProductSearch
import Search
import SwiftUI
import UIKit
import XCTest

extension SearchTailTests {
    /// 参考图只取设计系统的标准组件，不取待验页。卡内对照填色块和白底，卡外查第二张白卡及可见加载字样。
    func checkSkeleton(_ screen: SearchTailHarness, after first: CGRect, frame: CGRect) throws {
        let footer = try XCTUnwrap(screen.nodes.first { $0.id == "search.disclaimerFooter" })
        XCTAssertGreaterThanOrEqual(footer.frame.minY, frame.maxY - 1)
        XCTAssertTrue(screen.canvas.window.bounds.contains(frame))
        let image = ProductVisualRender.image(screen.canvas.window)
        let attachment = XCTAttachment(image: image)
        attachment.name = "search-tail-slow-page"
        attachment.lifetime = .keepAlways
        add(attachment)
        let actual = ProductVisualPixels(image)
        let ref = ProductCardSkeleton(accessibilityLabel: "加载中")
            .frame(width: frame.width)
            .background(CouliColor.backgroundCanvas)
            .environment(\.colorScheme, .light)
            .environment(\.dynamicTypeSize, .large)
        let renderer = ImageRenderer(content: ref)
        renderer.scale = image.scale
        let reference = try XCTUnwrap(renderer.uiImage)
        XCTAssertEqual(frame.height, reference.size.height, accuracy: 1)
        XCTAssertEqual(frame.width, first.width, accuracy: 1)
        let top = first.maxY + 2
        let area = CGRect(x: frame.minX + 4, y: top, width: frame.width - 8, height: footer.frame.minY - top - 2)
        XCTAssertGreaterThan(area.height, 0)
        let ink = actual.count(in: area) { min($0.red, $0.green, $0.blue) < 175 }
        XCTAssertEqual(ink, 0, "骨架卡只供读屏播报，结果和说明区之间不应有可见的加载文字或转圈")
        guard abs(frame.height - reference.size.height) <= 1 else { return }
        let expected = ProductVisualPixels(reference)
        let white = ProductVisualPixels.RGB(CouliColor.backgroundSurface, dark: false)
        let muted = ProductVisualPixels.RGB(CouliColor.backgroundMuted, dark: false)
        compareFill(muted, reference: expected, actual: actual, frame: frame)
        compareFill(white, reference: expected, actual: actual, frame: frame)
        let allWhite = actual.count(in: area) { $0.near(white, tolerance: 2) }
        let panelWhite = actual.count(in: area.intersection(frame)) { $0.near(white, tolerance: 2) }
        XCTAssertLessThan(allWhite - panelWhite, max(1, panelWhite / 10), "页尾只能有一张骨架卡")
    }

    private func compareFill(_ fill: ProductVisualPixels.RGB, reference: ProductVisualPixels,
                             actual: ProductVisualPixels, frame: CGRect) {
        // 距边缘一整点内都同色才纳入，避开不同像素对齐引起的圆角与边沿混色。
        var selected = 0
        var matches = 0
        for row in stride(from: CGFloat(4), to: frame.height - 4, by: 2) {
            for column in stride(from: CGFloat(4), to: frame.width - 4, by: 2) {
                let corners = [CGPoint(x: column - 1, y: row - 1), CGPoint(x: column + 1, y: row - 1),
                               CGPoint(x: column - 1, y: row + 1), CGPoint(x: column + 1, y: row + 1)]
                guard corners.allSatisfy({ reference.color(at: $0).near(fill, tolerance: 2) }) else { continue }
                selected += 1
                let hit = CGPoint(x: frame.minX + column, y: frame.minY + row)
                if actual.color(at: hit).near(fill, tolerance: 2) {
                    matches += 1
                }
            }
        }
        XCTAssertGreaterThan(selected, 100, "参考图应有可比较的 \(fill) 样本")
        XCTAssertGreaterThanOrEqual(matches * 100, selected * 99, "\(fill) 形状不符，\(matches)/\(selected)")
    }

    func testScrollingTowardLastResultStartsOnlyOneAdditionalRequest() async throws {
        let screen = try await SearchTailHarness.open(self, height: 844)
        defer { screen.close() }
        let numbers = Array(1...20)
        try screen.release(1, with: SearchTailHarness.results(numbers, more: true))
        await screen.waitFor("search.card.0")
        await screen.canvas.pump()
        XCTAssertEqual(screen.visits.count, 1)
        XCTAssertFalse(screen.snapshot.endReached)
        screen.excludeTail(except: ["search.loadMore"])
        let list = try XCTUnwrap(scrollViews(screen.canvas.window)
            .max { $0.contentSize.height < $1.contentSize.height })
        XCTAssertGreaterThan(list.contentSize.height, list.bounds.height)
        for _ in 0..<40 where screen.visits.count == 1 {
            let bottom = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
            list.contentOffset.y = min(list.contentOffset.y + list.bounds.height, bottom)
            await screen.canvas.pump(0.1)
        }
        await screen.held(2)
        await screen.waitFor(SearchTailHarness.loadingID)
        XCTAssertEqual(try screen.query(2)["cursor"], SearchTailHarness.cursor)
        XCTAssertFalse(screen.page.controller.loadMore())
        XCTAssertEqual(screen.snapshot.items.compactMap { $0["title"] as? String },
                       numbers.map { SearchTailHarness.title($0) })
        try screen.release(2, with: SearchTailHarness.results([21]))
        await waitUntil("未接到第二页") { screen.snapshot.endReached && screen.snapshot.items.count == 21 }
        for _ in 0..<3 {
            list.contentOffset.y = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
            await screen.canvas.pump(0.15)
        }
        try await screen.assertEnd(numbers + [21], count: 2)
    }

    private func scrollViews(_ view: UIView) -> [UIScrollView] {
        view.subviews.reduce(into: (view as? UIScrollView).map { [$0] } ?? []) { $0 += scrollViews($1) }
    }

    func testManualLoadMoreAndTrailingEmptyPagePreserveTheFirstPage() async throws {
        let screen = try await SearchTailHarness.open(self, height: 844)
        defer { screen.close() }
        let numbers = Array(1...20)
        try screen.release(1, with: SearchTailHarness.results(numbers, more: true))
        await screen.waitFor("search.card.0")
        let first = try screen.card(0, number: 1)
        XCTAssertEqual(screen.visits.count, 1)
        // 最后一张出现就会自动翻页，直接触发手动入口的同一条业务动作，不要求点按屏外控件。
        XCTAssertTrue(screen.page.controller.loadMore())
        await screen.held(2)
        XCTAssertEqual(try screen.query(2)["cursor"], SearchTailHarness.cursor)
        XCTAssertFalse(screen.page.controller.loadMore())
        try screen.release(2, with: SearchTailHarness.results([]))
        await waitUntil("空尾页也应结算到底") { screen.snapshot.endReached && !screen.snapshot.loadingMore }
        await screen.canvas.pump()
        try screen.assertFirstCard(first)
        XCTAssertEqual(screen.snapshot.phase, .content)
        XCTAssertEqual(screen.snapshot.items.compactMap { $0["title"] as? String },
                       numbers.map { SearchTailHarness.title($0) })
        XCTAssertFalse(screen.nodes.contains { $0.id == "search.empty" })
        XCTAssertFalse(screen.page.controller.loadMore())
        XCTAssertEqual(screen.visits.count, 2)
    }
}

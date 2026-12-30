@testable import Couli
import DesignSystem
import Foundation
import Product
import SwiftUI
import UIKit
import XCTest

/// 商品卡里的客服入口：`ProductPageConfig.onContact` 设了才出现，点击只触发这一个回调。
/// 页面配置取自真实 App 组装（`AppSearch.productPage`），只把各出口换成记录。
@MainActor
final class ProductContactEntryTests: ProductGalleryTestCase {
    private static let contact = "product.contact"
    private static let askAI = "product.askAI"

    private var canvas: A11yCanvas?
    private var events: [String] = []

    override func tearDown() async throws {
        canvas?.close()
        canvas = nil
        try await super.tearDown()
    }

    func testContactAppearsOnlyWhenSetAndOnlyCallsBack() async throws {
        let page = try makeHost(card: ProductVisualCards.screenshotCard("tb_coupon_range"))
        let config = page.search.productPage(page.destination)
        defer { config.controller.leave() }
        config.onBuyIntent = { [weak self] _ in self?.events.append("buy") }
        config.onAskAI = { [weak self] in self?.events.append("askAI") }
        config.onSimilar = { [weak self] _ in self?.events.append("similar") }
        config.onShare = { [weak self] _ in self?.events.append("share") }

        config.showAgent = true
        config.onContact = nil
        _ = try await mount(config)
        XCTAssertNil(element(Self.contact), "没设回调就没有客服入口")
        XCTAssertNotNil(element(Self.askAI), "前提：问 AI 照常")

        config.onContact = { [weak self] in self?.events.append("contact") }
        let sizes: [(CGFloat, DynamicTypeSize)] = [(390, .large), (320, .accessibility3)]
        for (width, size) in sizes {
            for agent in [true, false] {
                config.showAgent = agent
                let name = "\(Int(width))/\(size)/问 AI \(agent)"
                let card = try await mount(config, width: width, size: size)
                let button = try XCTUnwrap(element(Self.contact), "\(name)：缺客服入口")
                try assertContact(button, card: card, name: name)
                let ask = element(Self.askAI)
                XCTAssertEqual(ask != nil, agent, "\(name)：问 AI 可单独关闭，不影响客服")
                if let ask {
                    assertInside(ask.frame, card, "\(name)：问 AI 也在商品卡片内")
                    assertDisjoint(ask.frame, button.frame, "\(name)：两个入口命中区不重叠")
                }
                try await assertOnlyCallsBack(button, page: page, name: name)
            }
        }
    }

    // MARK: - 判据

    private func assertContact(_ button: A11yNode, card: CGRect, name: String) throws {
        XCTAssertTrue(button.isButton, "\(name)：是按钮")
        XCTAssertFalse(button.traits.contains(.notEnabled), "\(name)：可点")
        XCTAssertTrue(["客服", "联系客服"].contains(button.label), "\(name)：读屏名 \(button.label)")
        XCTAssertGreaterThanOrEqual(button.frame.width, 44 - 0.01, "\(name)：命中宽 ≥ 44")
        XCTAssertGreaterThanOrEqual(button.frame.height, 44 - 0.01, "\(name)：命中高 ≥ 44")
        assertInside(button.frame, card, "\(name)：在商品卡片内")
    }

    private func assertOnlyCallsBack(_ button: A11yNode, page: ProductVisualHost, name: String) async throws {
        events = []
        let router = page.fixture.routing.router
        let before = (requests: AppStubProtocol.requests.map(\.path), path: router.path.map(\.id),
                      tab: router.tabRoot.route)
        XCTAssertTrue(A11yTree.activate(button), name)
        await canvas?.pump(0.6)
        XCTAssertEqual(events, ["contact"], "\(name)：只触发客服回调一次")
        let sent = AppStubProtocol.requests.map(\.path).dropFirst(before.requests.count)
        XCTAssertEqual(sent.filter { $0.hasPrefix("/v1/links") || $0.hasPrefix("/v1/shares") }, [],
                       "\(name)：不购买、不转链")
        XCTAssertEqual(ProductExternalOpenTap.urls, [], "\(name)：不外跳")
        XCTAssertEqual(router.path.map(\.id), before.path, "\(name)：页面自己不换页")
        XCTAssertEqual(router.tabRoot.route, before.tab, "\(name)：不切标签")
    }

    // MARK: - 宿主

    /// 画布放高，整张商品卡都在屏内。返回商品卡片的框。
    private func mount(_ config: ProductPageConfig, width: CGFloat = 390, size: DynamicTypeSize = .large,
                       file: StaticString = #filePath, line: UInt = #line) async throws -> CGRect {
        canvas?.close()
        let probes = ProductVisualProbes()
        let next = A11yCanvas(AnyView(ProductDetailScreen(config: config)), width: width, height: 2000, size: size,
                              probe: probes.probe)
        canvas = next
        let ready = await next.wait { nodes in
            nodes.contains { $0.id == "product.buy" } && probes["product.card"] != nil
        }
        XCTAssertTrue(ready, "前提：详情内容已显示", file: file, line: line)
        await next.pump()
        return try probes.rect("product.card", file: file, line: line)
    }

    private func element(_ id: String) -> A11yNode? {
        canvas.flatMap { canvas in A11yTree.elements(canvas.root).first { $0.id == id } }
    }
}

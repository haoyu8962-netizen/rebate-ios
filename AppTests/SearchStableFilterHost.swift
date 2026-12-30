@testable import Couli
import DesignSystem
import ProductSearch
import Router
import Search
import SwiftUI
import UIKit
import XCTest

/// 只挂起本轮真实搜索请求。用订单、钱包等已有的本机 URLProtocol 宿主，不依赖服务器速度或固定等待。
@MainActor
struct SearchStableFilterHost {
    let app: MeAppFixture
    let search: AppSearch
    let page: SearchPageConfig
    let canvas: A11yCanvas
    let probes: A11yProbes
    let scrolls: Bool
    static let path = "/v1/products/search"
    static let price = "search.filter.price"
    static let sort = "search.sort.menu"

    var requests: [WalletStubProtocol.Recorded] {
        WalletStubProtocol.requests("GET", Self.path)
    }

    var snapshot: SearchSnapshot {
        page.controller.snapshot
    }

    func close() {
        canvas.close()
        app.router.path.removeAll()
        for request in requests where WalletStubProtocol.heldIds.contains(request.id) {
            WalletStubProtocol.release(request.id, with: .disconnect)
        }
    }

    /// 空态带推荐和有结果都足够长，能在同一个尺寸下实际滚动。去掉图片，不使用图片服务。
    static func reply(content: Bool) -> WalletStubProtocol.Reply {
        let products = DebugFakeSearch.first("taobao").map { item in
            var product = item
            product["image"] = NSNull()
            return product
        }
        let data: [String: Any] = [
            "items": content ? products : [], "fallback_items": content ? [] : products,
            "next_cursor": NSNull(), "has_more": false,
        ]
        return .envelope(code: 0, data: DebugFakeSearch.json(data), headers: [:])
    }

    func settle(_ phase: SearchPhase, count: Int) async throws {
        let ready = await canvas.wait { nodes in
            guard !page.showsPriceSheet, snapshot.phase == phase,
                  page.controller.inFlightCount == 0, requests.count >= count else { return false }
            if phase == .error {
                return nodes.contains { $0.isButton && $0.label == page.texts.text(SearchKeys.retry) }
            }
            return nodes.contains { $0.id == Self.price } &&
                nodes.contains { $0.id == Self.sort } &&
                nodes.contains { $0.id == (phase == .empty ? "search.empty" : "search.card.0") }
        }
        XCTAssertTrue(ready, A11yTree.dump(A11yTree.nodes(canvas.root)))
        XCTAssertEqual(snapshot.phase, phase)
        XCTAssertEqual(requests.count, count)
        XCTAssertEqual(app.router.path.last?.route, "Search")
        if phase == .empty {
            XCTAssertTrue(snapshot.items.isEmpty)
            XCTAssertFalse(snapshot.fallbackItems.isEmpty)
        } else if phase == .content {
            XCTAssertFalse(snapshot.items.isEmpty)
            XCTAssertTrue(snapshot.fallbackItems.isEmpty)
        }
    }

    func held(after round: Int) async throws -> Int {
        let ready = await canvas.wait { nodes in
            guard let request = requests.last, WalletStubProtocol.heldIds.contains(request.id),
                  !page.showsPriceSheet, snapshot.phase == .loading else { return false }
            return !nodes.contains { $0.id == "search.price.confirm" } &&
                nodes.contains { $0.id == "search.loading" || $0.label == page.texts.text(SearchKeys.loading) }
        }
        XCTAssertTrue(ready, A11yTree.dump(A11yTree.nodes(canvas.root)))
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(snapshot.queryRound, round + 1)
        XCTAssertEqual(snapshot.phase, .loading)
        XCTAssertTrue(snapshot.items.isEmpty && snapshot.fallbackItems.isEmpty)
        let request = try XCTUnwrap(requests.last)
        XCTAssertEqual(WalletStubProtocol.heldIds, [request.id])
        return request.id
    }
}

extension SearchStableFilterRowTests {
    func open(_ size: DynamicTypeSize) async throws -> SearchStableFilterHost {
        try A11yTree.enable(self)
        script.ok("GET /v1/config", """
        {"kf":{},"features":{"search_status":{"taobao":"on","jd":"on","pdd":"off"},
          "platform_status":{"taobao":"on","jd":"on","pdd":"not_launched"}}}
        """)
        script.on("GET " + SearchStableFilterHost.path, SearchStableFilterHost.reply(content: false), .hold)
        let app = make(account: nil)
        await app.loadConfig()
        let search = AppSearch(network: app.network, config: app.config, privacy: app.routing.privacy,
                               routing: app.routing, restorationDefaults: defaults, credentialsReadable: { true })
        app.router.open(RouteRequest(route: "Search", values: ["q": .string("旅行杯"), "platform": .string("taobao")],
                                     from: .inApp))
        let page = try search.searchPage(XCTUnwrap(app.router.path.last))
        let view = NavigationStack(path: .constant([true])) {
            Color.clear.navigationDestination(for: Bool.self) { _ in SearchView(config: page) }
        }
        let probes = A11yProbes()
        let canvas = A11yCanvas(AnyView(view), width: 375, height: 736, size: size, probe: probes.probe)
        let host = SearchStableFilterHost(app: app, search: search, page: page, canvas: canvas,
                                          probes: probes, scrolls: size >= .accessibility3)
        try await host.settle(.empty, count: 1)
        return host
    }
}

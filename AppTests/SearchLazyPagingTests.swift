@testable import Couli
import DesignSystem
import Foundation
import ProductSearch
import Router
import Search
import SwiftUI
import UIKit
import XCTest

/// iOS #22：搜索结果很多页时仍按需建卡、按需翻页。外层容器从 LazyVStack 换成 VStack 后，按需加载只靠内层 LazyVGrid；
/// 一旦失效，全部卡片一次建出，末张卡的 onAppear 会让页面一页接一页地请求到底。
/// 真实 App 组装的搜索页（OrdersAppFixture → AppTrade → AppSearch.searchPage → 生产 SearchView），本机假服务回 10 页、每页 20 张。
@MainActor
final class SearchLazyPagingTests: XCTestCase {
    private nonisolated static let pageSize = 20
    private nonisolated static let pageCount = 10

    /// 已回答的搜索页数（假服务在网络线程回答）。
    private final class Pages: @unchecked Sendable {
        private let lock = NSLock()
        private var served = 0

        var count: Int {
            lock.withLock { served }
        }

        func next() -> Int {
            lock.withLock {
                served += 1
                return served
            }
        }
    }

    private var suiteName = ""
    private var defaults: UserDefaults!
    private var canvas: A11yCanvas?
    private var fixture: OrdersAppFixture?
    private var pages = Pages()

    override func setUpWithError() throws {
        suiteName = "search-lazy-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let pages = Pages()
        self.pages = pages
        AppStubProtocol.reset()
        AppStubProtocol.install { Self.answer($0, pages) }
    }

    override func tearDown() async throws {
        canvas?.close()
        canvas = nil
        fixture = nil
        defaults?.removePersistentDomain(forName: suiteName)
        AppStubProtocol.reset()
    }

    func testLongListLoadsNextPageOnlyAfterScrolling() async throws {
        try await checkPaging(size: .large)
    }

    /// 200% 字号（原来滑动卡死的那一档）。
    func testLongListLoadsNextPageOnlyAfterScrollingAtLargeText() async throws {
        try await checkPaging(size: .accessibility2)
    }

    private func checkPaging(size: DynamicTypeSize) async throws {
        let canvas = try await open(size: size)
        await canvas.pump(2)
        XCTAssertEqual(pages.count, 1, "没有滚动，只应请求第 1 页")
        XCTAssertLessThan(builtCards(canvas), Self.pageSize, "没有滚动，不应建出整页卡片")

        let list = try XCTUnwrap(scrollViews(canvas.window).max { $0.contentSize.height < $1.contentSize.height })
        // 屏外行高是估算值，分几次滚到底。
        for _ in 0..<40 where pages.count == 1 {
            let bottom = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
            list.contentOffset.y = min(list.contentOffset.y + list.bounds.height, bottom)
            await canvas.pump(0.1)
        }
        await canvas.pump(2)
        XCTAssertEqual(pages.count, 2, "滚到第 1 页末尾只应多请求 1 页")
    }

    // MARK: - 宿主

    private func open(size: DynamicTypeSize) async throws -> A11yCanvas {
        try A11yTree.enable(self)
        let fixture = OrdersAppFixture.make(suiteName: suiteName, defaults: defaults)
        self.fixture = fixture
        let runner = fixture.runner
        let trade = AppTrade(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            login: fixture.login, credentialsReadable: { runner.credentialsReadable }, track: { _, _ in }
        )
        let search = AppSearch(network: fixture.network, config: fixture.config, privacy: fixture.privacy,
                               routing: fixture.routing, trade: trade, restorationDefaults: defaults,
                               credentialsReadable: { runner.credentialsReadable })
        let router = fixture.routing.router
        router.open(RouteRequest(route: "Search", values: ["q": .string("milk"), "platform": .string("taobao")],
                                 from: .inApp))
        let config = try search.searchPage(XCTUnwrap(router.path.last, "Router 没有推入 Search"))
        let canvas = A11yCanvas(AnyView(SearchView(config: config)), size: size)
        self.canvas = canvas
        let ready = await canvas.wait(10) { nodes in nodes.contains { $0.id == "search.card.0" } }
        XCTAssertTrue(ready, "没有出结果卡（请求 \(AppStubProtocol.requests.map(\.path))）")
        return canvas
    }

    private func builtCards(_ canvas: A11yCanvas) -> Int {
        Set(A11yTree.nodes(canvas.root).map(\.id).filter { $0.hasPrefix("search.card.") }).count
    }

    private func scrollViews(_ view: UIView) -> [UIScrollView] {
        view.subviews.reduce(into: (view as? UIScrollView).map { [$0] } ?? []) { $0 += scrollViews($1) }
    }

    private nonisolated static func answer(_ request: AppStubProtocol.Recorded,
                                           _ pages: Pages) -> AppStubProtocol.Reply {
        func envelope(_ data: String) -> AppStubProtocol.Reply {
            .json(status: 200, body: "{\"code\":0,\"msg\":\"\",\"data\":\(data),\"trace_id\":\"t-lazy\"}")
        }
        guard request.path == "/v1/products/search",
              let sample = DebugFakeSearch.answer(path: request.path, query: ["q": "milk", "platform": "taobao"]),
              var object = (try? JSONSerialization.jsonObject(with: Data(sample.data.utf8))) as? [String: Any],
              let card = (object["items"] as? [[String: Any]])?.first
        else { return envelope("{}") }
        let page = pages.next()
        object["items"] = (0..<pageSize).map { index in
            card.merging([
                "product_key": "tb:lazy-\(page)-\(index)", "item_ref": "lazy-\(page)-\(index)",
                "title": "第 \(page) 页第 \(index) 件",
            ]) { $1 }
        }
        object["has_more"] = page < pageCount
        object["next_cursor"] = page < pageCount ? "lazy-cursor-\(page + 1)" : NSNull()
        return envelope(DebugFakeSearch.json(object))
    }
}

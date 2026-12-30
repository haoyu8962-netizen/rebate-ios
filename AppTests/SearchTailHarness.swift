@testable import Couli
import DesignSystem
import Foundation
import ProductSearch
import Router
import Search
import SwiftUI
import UIKit
import XCTest

/// 生产 SearchView 和 AppSearch，只有本机 URLProtocol。每一页都要测试显式放行。
@MainActor
struct SearchTailHarness {
    static let path = "/v1/products/search"
    static let keyword = "旅行水杯"
    static let cursor = "tail-page-2"
    static let failure = "加载失败（6789ab）"
    static let focusID = "search.loadMoreRetry"
    static let loadingID = "search.loadingMore"

    let app: MeAppFixture
    let search: AppSearch
    let page: SearchPageConfig
    let canvas: A11yCanvas
    let probe: A11yProbes

    var snapshot: SearchSnapshot {
        page.controller.snapshot
    }

    var nodes: [A11yNode] {
        A11yTree.nodes(canvas.root)
    }

    var visits: [WalletStubProtocol.Recorded] {
        WalletStubProtocol.requests("GET", Self.path)
    }

    var retryFocusRequests: [String] {
        probe.focused.filter { $0 == Self.focusID }
    }

    var stops: [String] {
        A11yTree.stops(canvas.root).compactMap(\.accessibilityLabel)
    }

    static func config(taobao: String = "on") -> String {
        """
        {"kf":{},"features":{"search_status":{"taobao":"\(taobao)","jd":"on","pdd":"off"},
         "platform_status":{"taobao":"on","jd":"on","pdd":"not_launched"}}}
        """
    }

    static func open(_ test: MeTestCase, height: CGFloat = 1400) async throws -> Self {
        try A11yTree.enable(test)
        A11yAudit.installTap(test, voiceOver: true)
        test.script.ok("GET /v1/config", config())
        test.script.on("GET " + path, .hold)
        let app = test.make(account: nil)
        await app.loadConfig()
        let search = AppSearch(network: app.network, config: app.config, privacy: app.routing.privacy,
                               routing: app.routing, restorationDefaults: test.defaults, credentialsReadable: { true })
        app.router.open(RouteRequest(route: "Search", values: ["q": .string(keyword), "platform": .string("taobao")],
                                     from: .inApp))
        let destination = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(destination.route, "Search")
        let page = search.searchPage(destination)
        let view = NavigationStack(path: .constant([true])) {
            Color.clear.navigationDestination(for: Bool.self) { _ in SearchView(config: page) }
        }
        let probe = A11yProbes()
        let canvas = A11yCanvas(AnyView(view), width: 390, height: height, probe: probe.probe)
        let screen = Self(app: app, search: search, page: page, canvas: canvas, probe: probe)
        await screen.waitFor("search.loading")
        await screen.held(1)
        XCTAssertEqual(screen.snapshot.phase, .loading)
        screen.excludeTail()
        A11yPostTap.clear()
        return screen
    }

    func close() {
        page.controller.leave()
        canvas.close()
        app.router.path.removeAll()
    }

    static func title(_ index: Int) -> String {
        "本机样例\(index)号杯"
    }

    static func results(_ numbers: [Int], more: Bool = false,
                        platform: String = "taobao") throws -> WalletStubProtocol.Reply {
        let sample = try XCTUnwrap(DebugFakeSearch.first(platform).first)
        let items: [[String: Any]] = numbers.map { index in
            var item = sample
            let key = platform == "taobao" ? "tb" : "jd"
            item["product_key"] = "\(key):tail-\(index)"
            item["item_ref"] = "tail-\(index)"
            item["image"] = NSNull()
            item["title"] = title(index)
            return item
        }
        let data: [String: Any] = [
            "items": items, "has_more": more, "next_cursor": more ? cursor : NSNull(),
            "fallback_items": [],
        ]
        return .envelope(code: 0, data: DebugFakeSearch.json(data), headers: [:])
    }

    func held(_ count: Int) async {
        await waitUntil("未挂起第 \(count) 个搜索请求") {
            visits.count >= count && WalletStubProtocol.heldIds.contains(visits[count - 1].id)
        }
        XCTAssertEqual(visits.count, count)
    }

    func release(_ ordinal: Int, with reply: WalletStubProtocol.Reply) throws {
        let request = try XCTUnwrap(visits.dropFirst(ordinal - 1).first)
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(request.id))
        WalletStubProtocol.release(request.id, with: reply)
    }

    func query(_ ordinal: Int) throws -> [String: String] {
        let request = try XCTUnwrap(visits.dropFirst(ordinal - 1).first)
        var parts = URLComponents()
        parts.percentEncodedQuery = request.query
        var query: [String: String] = [:]
        for item in try XCTUnwrap(parts.queryItems) {
            XCTAssertNil(query[item.name], "参数重复 \(item.name)")
            query[item.name] = try XCTUnwrap(item.value)
        }
        return query
    }

    func waitFor(_ id: String) async {
        let ready = await canvas.wait { nodes in nodes.contains { $0.id == id } }
        XCTAssertTrue(ready, "缺少 \(id)\n" + A11yTree.dump(nodes))
    }

    func excludeTail(except ids: Set<String> = []) {
        let tail: Set<String> = ["search.loadMore", Self.loadingID, "search.loadMoreError", Self.focusID, "search.end"]
        let unwanted = tail.subtracting(ids)
        XCTAssertFalse(nodes.contains { unwanted.contains($0.id) }, A11yTree.dump(nodes))
        if !ids.contains("search.end") {
            XCTAssertFalse(stops.contains("没有更多了"))
        }
    }

    func element(_ id: String) throws -> A11yNode {
        let matches = nodes.filter { $0.id == id && $0.isElement }
        XCTAssertEqual(matches.count, 1, A11yTree.dump(nodes))
        return try XCTUnwrap(matches.first)
    }

    func card(_ index: Int, number: Int) throws -> CGRect {
        let id = "search.card.\(index)"
        let frame = try XCTUnwrap(nodes.first { $0.id == id }?.frame)
        XCTAssertFalse(frame.isEmpty)
        let title = Self.title(number)
        let buttons = nodes.filter { $0.inside(id) && $0.isElement && $0.isButton && $0.label.contains(title) }
        XCTAssertEqual(buttons.count, 1, A11yTree.dump(nodes))
        return frame
    }

    func assertFirstCard(_ original: CGRect) throws {
        let now = try card(0, number: 1)
        XCTAssertEqual(now.minY, original.minY, accuracy: 1)
        XCTAssertEqual(now.height, original.height, accuracy: 1)
        XCTAssertEqual(now.minX, original.minX, accuracy: 1)
        XCTAssertEqual(now.width, original.width, accuracy: 1)
        XCTAssertEqual(snapshot.items.first?["product_key"] as? String, "tb:tail-1")
    }

    func beginPaging() async throws {
        try release(1, with: Self.results([1], more: true))
        await held(2)
        await waitFor(Self.loadingID)
        XCTAssertEqual(snapshot.phase, .content)
        XCTAssertTrue(snapshot.loadingMore)
        XCTAssertFalse(snapshot.endReached)
        XCTAssertEqual(snapshot.items.count, 1)
        let first = try query(1)
        XCTAssertNil(first["cursor"])
        XCTAssertEqual(first["q"], Self.keyword)
        XCTAssertEqual(first["platform"], "taobao")
        var next = first
        next["cursor"] = Self.cursor
        XCTAssertEqual(try query(2), next)
        excludeTail(except: [Self.loadingID])
    }

    func failPage(_ ordinal: Int = 2, code: Int = 50001, title: String = "加载失败（6789ab）") async throws {
        A11yPostTap.clear()
        let headers = code == 42901 ? ["Retry-After": "60"] : [:]
        try release(ordinal, with: .envelope(code: code, data: "{}", headers: headers))
        await waitFor(Self.focusID)
        XCTAssertEqual(snapshot.phase, .content)
        XCTAssertFalse(snapshot.loadingMore)
        XCTAssertFalse(snapshot.endReached)
        XCTAssertEqual(snapshot.loadMoreError?.code, code)
        XCTAssertEqual(snapshot.items.count, 1)
        excludeTail(except: ["search.loadMoreError", Self.focusID])
        let error = try element("search.loadMoreError")
        let retry = try element(Self.focusID)
        XCTAssertEqual(error.label, title)
        XCTAssertEqual(retry.label, "重试")
        XCTAssertTrue(retry.isButton)
        let labels = stops
        XCTAssertLessThan(try XCTUnwrap(labels.firstIndex(of: title)), try XCTUnwrap(labels.firstIndex(of: "重试")))
        XCTAssertEqual(labels.filter { $0.contains("6789ab") }, [title])
        XCTAssertFalse(labels.contains { $0.contains("stub-trace-") })
        let post = await A11yAudit.waitAnnouncement(containing: "6789ab")
        XCTAssertEqual(post?.text, title)
        XCTAssertEqual(post?.queued, false)
        XCTAssertTrue(retryFocusRequests.isEmpty)
    }

    func assertEnd(_ numbers: [Int], count: Int) async throws {
        await waitFor("search.end")
        XCTAssertEqual(snapshot.phase, .content)
        XCTAssertTrue(snapshot.endReached)
        XCTAssertFalse(snapshot.loadingMore)
        XCTAssertNil(snapshot.loadMoreError)
        XCTAssertEqual(snapshot.items.compactMap { $0["title"] as? String }, numbers.map { Self.title($0) })
        XCTAssertEqual(try element("search.end").label, "没有更多了")
        XCTAssertEqual(stops.filter { $0 == "没有更多了" }.count, 1)
        excludeTail(except: ["search.end"])
        XCTAssertFalse(page.controller.loadMore())
        XCTAssertFalse(page.controller.retry())
        await canvas.pump()
        XCTAssertEqual(visits.count, count)
        XCTAssertEqual(page.controller.inFlightCount, 0)
    }
}

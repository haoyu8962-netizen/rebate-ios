@testable import Couli
import DesignSystem
import ProductSearch
import Router
import Search
import SwiftUI
import UIKit
import XCTest

/// SearchSmokeTests 的首次搜索路径。沿用真实搜索栏、系统键盘、页面操作和 App 内路由。
/// 两种响应时序均不碰动画开关或 XCTest 的等待设置。
@MainActor
final class SearchFinishTests: MeTestCase {
    typealias Host = SearchStableFilterHost
    let trace = SearchFinishTrace()
    let keyword = "milk"

    func testFirstSubmitWithImmediateReplyDismissesSearchAndOpensPriceAndProduct() async throws {
        try await submit(hold: false)
    }

    func testFirstSubmitWhileHeldFinishesDismissalBeforeReplyAndOpensPriceAndProduct() async throws {
        try await submit(hold: true)
    }

    private func submit(hold: Bool) async throws {
        let host = try await open(hold: hold)
        defer {
            trace.finish()
            host.close()
        }
        let initial = try await typeAndSubmit(host)
        if hold {
            let pending = await host.canvas.wait { _ in
                guard let first = host.requests.first else { return false }
                return host.snapshot.phase == .loading && WalletStubProtocol.heldIds.contains(first.id)
            }
            trace.record("等待商品响应", host: host, controller: initial)
            XCTAssertTrue(pending, dump(host))
            let request = try XCTUnwrap(host.requests.first)
            XCTAssertEqual(WalletStubProtocol.heldIds, [request.id])
            try await verifyDismissal(host, initial: initial, stage: "未放行时")
            XCTAssertEqual(host.snapshot.phase, .loading)
            XCTAssertTrue(host.snapshot.items.isEmpty)
            XCTAssertFalse(A11yTree.nodes(host.canvas.root).contains { $0.id == "search.card.0" })
            XCTAssertEqual(WalletStubProtocol.heldIds, [request.id])
            WalletStubProtocol.release(request.id, with: Host.reply(content: true))
        }
        // 同 SearchSmokeTests.search 的首卡等待，首卡出现和搜索会话收起分别记录。
        let card = await host.canvas.wait(15) { nodes in nodes.contains { $0.id == "search.card.0" } }
        trace.record("首次出现首卡", host: host, controller: initial, shot: !card)
        XCTAssertTrue(card, dump(host))
        try await host.settle(.content, count: 1)
        try await verifyDismissal(host, initial: initial, stage: "首卡可见时")
        XCTAssertTrue(WalletStubProtocol.heldIds.isEmpty)
        try await checkPriceAndProduct(host, initial: initial)
    }

    private func open(hold: Bool) async throws -> Host {
        try A11yTree.enable(self)
        XCTAssertTrue(UIView.areAnimationsEnabled)
        script.ok("GET /v1/config", """
        {"kf":{},"features":{"search_status":{"taobao":"on","jd":"on","pdd":"off"},
          "platform_status":{"taobao":"on","jd":"on","pdd":"not_launched"}}}
        """)
        script.on("GET " + Host.path, hold ? .hold : Host.reply(content: true))
        let app = make(account: nil)
        await app.loadConfig()
        let search = AppSearch(network: app.network, config: app.config, privacy: app.routing.privacy,
                               routing: app.routing, restorationDefaults: defaults, credentialsReadable: { true })
        app.router.open(RouteRequest(route: "Search", from: .inApp))
        let destination = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(destination.route, "Search")
        XCTAssertNil(destination.params["q"])
        let page = search.searchPage(destination)
        let view = NavigationStack(path: .constant([true])) {
            Color.clear.navigationDestination(for: Bool.self) { _ in SearchView(config: page) }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let size = scene.coordinateSpace.bounds.size
        let probes = A11yProbes()
        trace.begin()
        let canvas = A11yCanvas(AnyView(view), width: size.width, height: size.height, probe: probes.probe)
        return Host(app: app, search: search, page: page, canvas: canvas, probes: probes, scrolls: false)
    }

    private func typeAndSubmit(_ host: Host) async throws -> UISearchController {
        let window = host.canvas.window
        let mounted = await host.canvas.wait(10) { _ in
            guard let controller = self.visibleSearch(window.rootViewController) else { return false }
            return !host.snapshot.tabs.isEmpty && !controller.isBeingPresented && !controller.isBeingDismissed &&
                controller.transitionCoordinator == nil && window.rootViewController?.transitionCoordinator == nil
        }
        let search = try XCTUnwrap(visibleSearch(window.rootViewController), dump(host))
        trace.record("首次到达无关键词页面", host: host, controller: search, shot: !mounted)
        XCTAssertTrue(mounted)
        XCTAssertEqual(host.snapshot.phase, .idle)
        XCTAssertTrue(host.page.input.isEmpty)
        XCTAssertTrue(host.snapshot.keyword.isEmpty)
        XCTAssertTrue(host.requests.isEmpty)
        let field = search.searchBar.searchTextField
        XCTAssertTrue(field.text?.isEmpty != false)
        XCTAssertTrue(field.isFirstResponder || field.becomeFirstResponder())
        let ready = await host.canvas.wait { _ in
            search.isActive && field.isFirstResponder && !search.isBeingPresented &&
                search.transitionCoordinator == nil && self.trace.keyboardVisible(in: window)
        }
        trace.record("系统搜索正在编辑", host: host, controller: search, shot: !ready)
        _ = try XCTUnwrap(ready ? search : nil, "前置缺失，需系统搜索栏已激活并实际弹出软件键盘\n\(dump(host))")
        field.insertText(keyword)
        let typed = await host.canvas.wait { nodes in
            guard field.text == self.keyword, host.page.input == self.keyword else { return false }
            return nodes
                .contains { $0.isButton && $0.isElement && ($0.id == "search.submit" || $0.inside("search.submit")) }
        }
        trace.record("提交前", host: host, controller: search, shot: !typed)
        XCTAssertTrue(typed, dump(host))
        XCTAssertTrue(field.isFirstResponder && search.isActive)
        XCTAssertTrue(host.requests.isEmpty)
        XCTAssertTrue(host.snapshot.keyword.isEmpty)
        XCTAssertFalse(host.page.history.keywords.contains(keyword))
        let submit = try host.button("search.submit")
        XCTAssertTrue(A11yTree.activate(submit))
        trace.record("激活搜索", host: host, controller: search)
        return search
    }

    func visibleSearch(_ root: UIViewController?) -> UISearchController? {
        guard let root else { return nil }
        if let search = root.navigationItem.searchController, search.searchBar.window != nil {
            return search
        }
        for child in root.children {
            if let search = visibleSearch(child) {
                return search
            }
        }
        return nil
    }

    func dump(_ host: Host) -> String {
        A11yTree.dump(A11yTree.nodes(host.canvas.root))
    }
}

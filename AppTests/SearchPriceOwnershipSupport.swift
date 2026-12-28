@testable import Couli
import DesignSystem
import Foundation
import ProductSearch
import Router
import Search
import SwiftUI
import UIKit
import XCTest

/// 走真实路由和 SearchPageState 解码。恢复页的 20–50 为已提交条件，50–100 为未提交草稿。
extension SearchPriceOwnershipTests {
    typealias Host = SearchStableFilterHost

    func screen(restoring: Bool = false, size: DynamicTypeSize = .large) async throws -> Host {
        try A11yTree.enable(self)
        A11yAudit.installTap(self, voiceOver: true)
        script.ok("GET /v1/config", """
        {"kf":{},"features":{"search_status":{"taobao":"on","jd":"on","pdd":"off"},
          "platform_status":{"taobao":"on","jd":"on","pdd":"not_launched"}}}
        """)
        let key = "GET " + Host.path
        if restoring {
            script.on(key, .hold)
        } else {
            script.on(key, Host.reply(content: false), .hold)
        }
        let app = make(account: nil)
        await app.loadConfig()
        let search = AppSearch(network: app.network, config: app.config, privacy: app.routing.privacy,
                               routing: app.routing, restorationDefaults: defaults, credentialsReadable: { true })
        let values: [String: JSONValue] = ["q": .string("旅行杯"), "platform": .string("taobao")]
        app.router.open(RouteRequest(route: "Search", values: values, from: .inApp))
        let destination = try XCTUnwrap(app.router.path.last)
        if restoring {
            let saved = SearchPageState(conditions: applied, input: applied.keyword, priceDraftMin: "50",
                                        priceDraftMax: "100", priceSheetOpen: true)
            search.restoration.save(try XCTUnwrap(saved.encoded()), for: destination.id)
            XCTAssertEqual(SearchPageState.decode(search.restoration.pageState(for: destination.id)), saved)
        }
        let page = search.searchPage(destination)
        let view = NavigationStack(path: .constant([true])) {
            Color.clear.navigationDestination(for: Bool.self) { _ in SearchView(config: page) }
        }
        let probe = A11yProbes()
        let canvas = A11yCanvas(AnyView(view), width: 390, height: 1100, size: size, probe: probe.probe)
        return Host(app: app, search: search, page: page, canvas: canvas, probes: probe,
                    scrolls: size >= .accessibility3)
    }

    func waiting(_ host: Host, restoring: Bool = false) async throws -> Int {
        let request: Int
        if restoring {
            await waitUntil("恢复后只按已提交条件重查一次") {
                guard let first = host.requests.first else { return false }
                return WalletStubProtocol.heldIds.contains(first.id) && host.page.showsPriceSheet
            }
            request = try XCTUnwrap(host.requests.first?.id)
            try await expectDraft(host)
        } else {
            try await host.settle(.empty, count: 1)
            request = try await host.applyPrice()
            let closed = await host.canvas.wait { nodes in
                host.canvas.window.rootViewController?.presentedViewController == nil &&
                    nodes.contains { $0.id == Host.price && $0.isElement }
            }
            XCTAssertTrue(closed)
        }
        await host.canvas.pump()
        XCTAssertEqual(host.snapshot.phase, .loading)
        XCTAssertEqual(host.requests.count, restoring ? 1 : 2)
        XCTAssertEqual(host.snapshot.queryRound, host.requests.count)
        XCTAssertEqual(host.snapshot.conditions, applied)
        let query = try XCTUnwrap(host.requests.last?.query)
        XCTAssertTrue(query.contains("price_min_fen=2000") && query.contains("price_max_fen=5000"))
        XCTAssertEqual(WalletStubProtocol.heldIds, [request])
        assertFocus(host, [])
        A11yPostTap.clear()
        return request
    }

    func openNewDraft(_ host: Host) async throws {
        let previous = host.requests.count
        XCTAssertTrue(A11yTree.activate(try host.button(Host.price)))
        let ready = await host.canvas.wait { nodes in
            host.page.showsPriceSheet && host.page.priceDraftMin == "20" && host.page.priceDraftMax == "50" &&
                nodes.contains { $0.id == "search.price.confirm" }
        }
        XCTAssertTrue(ready)
        let next = try XCTUnwrap(A11yTree.node("search.price.preset.50_100", in: host.canvas.root))
        XCTAssertTrue(A11yTree.activate(next))
        try await expectDraft(host)
        XCTAssertEqual(host.requests.count, previous)
    }

    func expectDraft(_ host: Host) async throws {
        let visible = await host.canvas.wait { nodes in
            host.page.showsPriceSheet && host.page.priceDraftMin == "50" && host.page.priceDraftMax == "100" &&
                nodes.contains { $0.id == "search.price.min" } && nodes.contains { $0.id == "search.price.max" } &&
                nodes.contains { $0.id == "search.price.confirm" }
        }
        XCTAssertTrue(visible, A11yTree.dump(A11yTree.nodes(host.canvas.root)))
        let modal = try XCTUnwrap(host.canvas.window.rootViewController?.presentedViewController)
        XCTAssertTrue(modal.view.window === host.canvas.window)
        XCTAssertTrue(host.page.state().priceSheetOpen)
        XCTAssertEqual(host.snapshot.conditions, applied)
    }

    func dismissDraft(_ host: Host, closeButton: Bool = false) async throws {
        let previous = host.requests.count
        if closeButton {
            let modal = try XCTUnwrap(host.canvas.window.rootViewController?.presentedViewController)
            let label = host.page.texts.text(SearchKeys.sheetClose)
            let buttons = A11yTree.elements(modal.view).filter { $0.isButton && $0.label == label }
            let close = try XCTUnwrap(buttons.count == 1 ? buttons.first : nil)
            XCTAssertFalse(close.traits.contains(.notEnabled))
            XCTAssertTrue(A11yTree.activate(close))
        } else {
            let field = try XCTUnwrap(A11yTree.node("search.price.min", in: host.canvas.root))
            XCTAssertTrue(A11yTree.escape(from: field.object))
        }
        let closed = await host.canvas.wait { nodes in
            !host.page.showsPriceSheet && host.canvas.window.rootViewController?.presentedViewController == nil &&
                !nodes.contains { $0.id == "search.price.confirm" } &&
                nodes.contains { $0.id == Host.price && $0.isElement }
        }
        XCTAssertTrue(closed, A11yTree.dump(A11yTree.nodes(host.canvas.root)))
        await host.canvas.pump()
        XCTAssertNil(host.page.priceDraftMin)
        XCTAssertNil(host.page.priceDraftMax)
        XCTAssertFalse(host.page.state().priceSheetOpen)
        XCTAssertEqual(host.snapshot.conditions, applied)
        XCTAssertEqual(host.requests.count, previous)
        XCTAssertTrue(try host.button(Host.price).traits.contains(.selected))
    }

    func failHeld(_ request: Int, on host: Host) async throws -> String {
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(request))
        WalletStubProtocol.release(request, with: .envelope(code: 50401, data: "{}", headers: [:]))
        await waitUntil("底层结果应确实为失败") {
            host.snapshot.phase == .error && host.page.controller.inFlightCount == 0
        }
        await host.canvas.pump()
        let error = try XCTUnwrap(host.snapshot.error)
        XCTAssertEqual(error.code, 50401)
        let text = SearchErrorText.text(error, texts: host.page.texts, currentPlatform: host.snapshot.platform)
        XCTAssertFalse(text.isEmpty)
        XCTAssertEqual(host.snapshot.conditions, applied)
        return text
    }

    func visibleFailure(_ host: Host, text: String, count: Int) async throws {
        try await host.settle(.error, count: count)
        let announcement = await A11yAudit.waitAnnouncement(containing: text)
        XCTAssertEqual(announcement?.text, text)
        XCTAssertEqual(announcement?.queued, false)
        assertSpoken(text, count: 1)
        assertFocus(host, [])
        _ = try visibleRetry(host)
    }

    func finishAndRetry(_ host: Host, text: String, count: Int) async throws {
        try await visibleFailure(host, text: text, count: count)
        A11yAudit.finishAnnouncement(text)
        await waitUntil("错误播完后必须实际发起一次重试移焦") { host.probes.focused.contains(self.retryID) }
        A11yAudit.finishAnnouncement(text)
        await host.canvas.pump()
        assertFocus(host, [retryID])
        assertSpoken(text, count: 1)
        try await retrySameQuery(host, count: count)
        assertFocus(host, [retryID])
    }

    func retrySameQuery(_ host: Host, count: Int) async throws {
        let previous = try XCTUnwrap(host.requests.last)
        script.on("GET " + Host.path, Host.reply(content: true))
        XCTAssertTrue(A11yTree.activate(try visibleRetry(host)))
        try await host.settle(.content, count: count + 1)
        await host.canvas.pump()
        XCTAssertEqual(host.requests.last?.query, previous.query)
        XCTAssertEqual(host.snapshot.conditions, applied)
        XCTAssertEqual(host.snapshot.queryRound, count + 1)
    }

    private func visibleRetry(_ host: Host) throws -> A11yNode {
        let label = host.page.texts.text(SearchKeys.retry)
        let matches = A11yTree.elements(host.canvas.root).filter { $0.isButton && $0.label == label }
        let retry = try XCTUnwrap(matches.count == 1 ? matches.first : nil)
        XCTAssertFalse(retry.traits.contains(.notEnabled))
        XCTAssertTrue(host.canvas.window.bounds.intersects(retry.frame))
        return retry
    }

    func assertFocus(_ host: Host, _ targets: [String], file: StaticString = #filePath, line: UInt = #line) {
        let watched = [Host.price, retryID, "search.loadMoreRetry"]
        XCTAssertEqual(host.probes.focused.filter { watched.contains($0) }, targets, file: file, line: line)
    }

    func assertSpoken(_ text: String, count: Int, file: StaticString = #filePath, line: UInt = #line) {
        let events = A11yPostTap.announcements
        let messages = events.compactMap(\.text).filter { $0.contains(text) }
        XCTAssertEqual(messages, Array(repeating: text, count: count), file: file, line: line)
        // 匹配词的排队提示可以保留。其他打断式播报也会抢走当前输入或半屏的反馈。
        let interruptions = events.filter { !$0.queued }.map { $0.text ?? "" }
        XCTAssertEqual(interruptions, Array(repeating: text, count: count), file: file, line: line)
    }
}

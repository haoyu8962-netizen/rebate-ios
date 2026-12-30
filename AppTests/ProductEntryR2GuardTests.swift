import Clipboard
@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import Privacy
import Router
import Search
import SwiftUI
import UIKit
import XCTest

/// app-product-detail §1、§6 和 app-search §6。只改变入口和本地响应，不预先把商品标成不可买。
@MainActor
final class ProductEntryR2GuardTests: XCTestCase {
    private let key = "tb:visual-milk"
    private let title = "全脂纯牛奶"
    private let searchPath = "/v1/products/search"
    private let parsePath = "/v1/inputs/parse"
    private let siblingKey = "tb:another-milk"

    private struct Detail {
        let router: Router
        let canvas: A11yCanvas
        let probes: ProductVisualProbes
    }

    private var detailPath: String {
        "/v1/products/\(key)"
    }

    private var paths: [String] {
        AppStubProtocol.requests.map { $0.path.removingPercentEncoding ?? $0.path }
    }

    private func app(replies: [String: String]) throws -> (OrdersAppFixture, AppSearch) {
        try A11yTree.enable(self)
        let suite = "ProductEntryR2GuardTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        AppStubProtocol.reset()
        ProductVisualImages.install()
        install(replies)
        let fixture = OrdersAppFixture.make(suiteName: suite, defaults: defaults)
        addTeardownBlock { @MainActor in
            fixture.routing.router.path.removeAll()
            ProductVisualImages.uninstall()
            AppStubProtocol.reset()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default
                .removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        }
        let runner = fixture.runner
        let trade = AppTrade(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            login: fixture.login, credentialsReadable: { runner.credentialsReadable }, track: { _, _ in }
        )
        let search = AppSearch(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            trade: trade, restorationDefaults: defaults, credentialsReadable: { runner.credentialsReadable }
        )
        search.orders = fixture.orders
        return (fixture, search)
    }

    private func install(_ replies: [String: String]) {
        let empty = ProductVisualCards.envelope([:])
        AppStubProtocol.install { request in
            .json(status: 200, body: replies[request.path.removingPercentEncoding ?? request.path] ?? empty)
        }
    }

    /// 同一件有头图、券、有效价格和购买动作的正常商品。下架时继续返回正返利，不能靠缺字段或 0 元碰巧过关。
    private func offer() throws -> [String: Any] {
        var card = try ProductVisualCards.screenshotCard("tb_coupon_range")
        XCTAssertEqual(card["product_key"] as? String, key)
        XCTAssertEqual(card["platform"] as? String, "taobao")
        XCTAssertEqual(card["availability"] as? String, "ok")
        XCTAssertGreaterThan(try XCTUnwrap(card["rebate_min_fen"] as? Int), 0)
        card["title"] = title
        card["rebate_basis"] = "normal"
        card["item_ref"] = "ref-current"
        return card
    }

    private func noRebate() throws -> [String: Any] {
        var card = try offer()
        card["rebate_basis"] = "no_rebate"
        card["rebate_min_fen"] = 0
        card["rebate_max_fen"] = 0
        card["est_net_price_fen"] = NSNull()
        card["cta"] = ["text_key": "btn.buy.no_rebate"]
        return card
    }

    /// 用当前构建注册的 scheme 进 AppRouting，不给 parse 种子，也不调用购买后的更新方法。
    private func openDeepLink(_ body: String) async throws -> Detail {
        let (fixture, search) = try app(replies: [detailPath: body])
        let router = fixture.routing.router
        let scheme = try XCTUnwrap(AppRouting.deepLinkConfig.schemes.first)
        let url = try XCTUnwrap(URL(string: "\(scheme)://r/ProductDetail?platform=taobao&product_key=tb%3Avisual-milk"))
        fixture.routing.handle(url: url)
        await waitUntil("深链没有进入商品详情", timeout: 7) { router.path.last?.route == "ProductDetail" }
        let destination = try XCTUnwrap(router.path.last)
        XCTAssertEqual(destination.params["product_key"]?.stringValue, key)
        XCTAssertEqual(router.path.map(\.route), ["ProductDetail"])
        let probes = ProductVisualProbes()
        let view = ProductDetailRouteView(destination: destination)
            .environmentObject(search)
            .environmentObject(fixture.login)
        let canvas = A11yCanvas(AnyView(view), height: 1600, probe: probes.probe)
        let settled = await canvas.wait { nodes in
            self.paths.contains(self.detailPath) && nodes.contains {
                $0.id == "product.buy" || $0.id == "product.title"
                    || $0.label.contains(ClipboardDraftTexts.text("no_rebate.notice"))
                    || $0.label.contains(ClipboardDraftTexts.text("error.30141"))
            }
        }
        await canvas.pump(0.2)
        XCTAssertTrue(settled, "必须看到 getProduct 已结算的页面，实际请求 \(paths)")
        XCTAssertEqual(paths.filter { $0.hasPrefix("/v1/products/") }, [detailPath])
        XCTAssertFalse(paths.contains(parsePath))
        return Detail(router: router, canvas: canvas, probes: probes)
    }

    func testAvailableDeepLinkActuallyDisplaysTheOfferWithPriceTrendAndBuy() async throws {
        let page = try await openDeepLink(ProductVisualCards.envelope(offer()))
        defer { page.canvas.close() }
        for id in ["product.hero", "product.amount.price", "product.priceTrend.toggle", "product.buy"] {
            XCTAssertFalse(try page.probes.rect(id).isEmpty, id)
        }
        let elements = A11yTree.elements(page.canvas.root)
        XCTAssertTrue(elements.contains { $0.label.contains(title) })
        XCTAssertTrue(elements.contains { $0.id == "product.buy" && $0.isButton && !$0.traits.contains(.notEnabled) })
    }

    func testDeepLinkNoRebateHidesOfferAndOpensSimilarSearch() async throws {
        try await checkBlockedEntry(ProductVisualCards.envelope(noRebate()), notice: "no_rebate.notice", name: title)
    }

    func testDeepLinkOffShelfHidesEvenTheGrayscaleHeroAndOpensSimilarSearch() async throws {
        var card = try offer()
        card["availability"] = "off_shelf"
        try await checkBlockedEntry(ProductVisualCards.envelope(card), notice: "error.30141", name: title)
    }

    func testDeepLink30141WithoutCardOffersEmptyNameSearchInsteadOfADeadEnd() async throws {
        try await checkBlockedEntry(ProductVisualCards.errorEnvelope(30141), notice: "error.30141", name: nil)
    }

    func testDeepLinkNoRebateWithoutTitleOffersEmptyNameSearch() async throws {
        var card = try noRebate()
        card["title"] = NSNull()
        try await checkBlockedEntry(ProductVisualCards.envelope(card), notice: "no_rebate.notice", name: nil)
    }

    private func checkBlockedEntry(_ body: String, notice: String, name: String?,
                                   file: StaticString = #filePath, line: UInt = #line) async throws {
        let page = try await openDeepLink(body)
        let canvas = page.canvas
        let router = page.router
        defer { canvas.close() }
        let detail = try XCTUnwrap(router.path.last)
        let nodes = A11yTree.nodes(canvas.root)
        let visible = nodes.filter { $0.isElement && !$0.frame.isEmpty && canvas.window.bounds.intersects($0.frame) }
        let reason = ClipboardDraftTexts.text(notice)
        let action = ClipboardDraftTexts.text(name == nil ? "clipboard.search_by_name" : "btn.search_similar")
        XCTAssertFalse(reason.isEmpty || action.isEmpty, file: file, line: line)
        XCTAssertTrue(visible.contains { $0.label.contains(reason) }, A11yTree.dump(visible), file: file, line: line)
        let forbidden = ["product.hero", "product.image", "product.title", "product.card", "product.header",
                         "product.amount", "product.priceTrend", "product.rebateTag", "product.benefitTags",
                         "product.disclaimer", "product.buy", "product.bottomBar", "product.askAI", "product.share"]
        let ids = Set(nodes.map(\.id)).union(page.probes.records.keys)
        let found = ids.filter { id in forbidden.contains { id == $0 || id.hasPrefix($0 + ".") } }
        XCTAssertTrue(found.isEmpty, "仍露出商品详情 \(found.sorted())", file: file, line: line)
        XCTAssertFalse(visible.contains {
            $0.label.contains(title) || $0.label.contains("46.78") || $0.label.contains("价格走势")
                || ($0.isButton && ($0.label.contains("购买") || $0.label == ClipboardDraftTexts.text("clipboard.retry")))
        }, A11yTree.dump(visible), file: file, line: line)
        let correction = try XCTUnwrap(visible.first { $0.isButton && $0.label.contains(action) },
                                       "缺少可操作的\(action)\n\(A11yTree.dump(visible))", file: file, line: line)
        XCTAssertFalse(correction.traits.contains(.notEnabled), file: file, line: line)
        XCTAssertTrue(A11yTree.activate(correction), file: file, line: line)
        await canvas.pump()
        let destination = try XCTUnwrap(router.path.last)
        XCTAssertEqual(destination.route, "Search", file: file, line: line)
        XCTAssertEqual(destination.params["q"]?.stringValue ?? "", name ?? "", file: file, line: line)
        if name != nil {
            XCTAssertEqual(destination.params["platform"]?.stringValue, "taobao", file: file, line: line)
            router.close(destination)
            XCTAssertEqual(router.path.last?.id, detail.id, "返回原不可推页", file: file, line: line)
        }
        XCTAssertEqual(paths.filter { $0 == detailPath }, [detailPath], file: file, line: line)
        XCTAssertFalse(paths.contains { $0.hasSuffix("/price-trend") || $0.hasSuffix("/open") }, file: file, line: line)
    }
}

extension ProductEntryR2GuardTests {
    /// 搜索服务照常返回两件可买的同名商品。原键也有全新的报价、卡片编号和引用，不能靠这些字段去重。
    private func sameTitleResults(originalFirst: Bool) throws -> String {
        var original = try offer()
        original["card_id"] = "refreshed-card"
        original["item_ref"] = "ref-refreshed"
        original["link_id"] = "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5a71"
        var sibling = original
        sibling["product_key"] = siblingKey
        sibling["card_id"] = "sibling-card"
        sibling["item_ref"] = "ref-sibling"
        sibling["link_id"] = "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5a72"
        return ProductVisualCards.envelope([
            "items": originalFirst ? [original, sibling] : [sibling, original],
            "fallback_items": [Any](), "has_more": false, "next_cursor": NSNull(),
        ])
    }

    private func attachClipboard(_ fixture: OrdersAppFixture, search: AppSearch) -> AppClipboard {
        let client = fixture.network.client
        let clipboard = AppClipboard(
            system: FakeSystemClipboard(), store: MemoryClipboardHashStore(), api: client,
            router: fixture.routing.router,
            deps: AppClipboard.Deps(
                privacy: { fixture.privacy.routerPrivacy }, privacyPrompting: { fixture.routing.showsPrivacyDialog },
                forceUpdate: { fixture.routing.mustShowForceUpdate }, configJson: { fixture.config.snapshotJson },
                guest: { !fixture.login.loggedIn }, sessionGeneration: { client.sessionGeneration },
                networkEpoch: { client.invalidationTicket }
            )
        )
        search.clipboard = clipboard
        clipboard.sceneActive()
        return clipboard
    }

    func testPastedNoRebateSimilarAndRequeryOnlyOpenTheOtherSameTitleProduct() async throws {
        let link = "https://e.tb.cn/h.Demo01"
        let row: [String: Any] = [
            "hit": ["platform": "taobao", "kind": "url", "raw": link], "card": try noRebate(),
        ]
        let (fixture, search) = try app(replies: [
            parsePath: ProductVisualCards.envelope(["results": [row]]),
            searchPath: sameTitleResults(originalFirst: true),
        ])
        let clipboard = attachClipboard(fixture, search: search)
        let router = fixture.routing.router
        router.open(RouteRequest(route: "Search", from: .inApp))
        let destination = try XCTUnwrap(router.path.last)
        let page = search.searchPage(destination)
        page.start()
        try XCTUnwrap(clipboard.beginSearchPaste(page, id: destination.id))(link)
        XCTAssertTrue(page.submitInput())
        await clipboard.waitForParse()
        XCTAssertEqual(paths.filter { $0 == parsePath || $0 == searchPath }, [parsePath])
        XCTAssertEqual(router.path.map(\.id), [destination.id])
        let canvas = A11yCanvas(AnyView(SearchView(config: page)), height: 1500)
        defer { canvas.close() }
        await canvas.pump()
        let nodes = A11yTree.elements(canvas.root)
        XCTAssertTrue(nodes.contains { $0.label.contains(ClipboardDraftTexts.text("no_rebate.notice")) })
        let similar = try XCTUnwrap(nodes.first {
            $0.isButton && $0.label.contains(ClipboardDraftTexts.text("btn.search_similar"))
        }, A11yTree.dump(nodes))
        XCTAssertTrue(A11yTree.activate(similar))
        try await checkOnlySibling(canvas, page: page, router: router, query: title)

        // 再改词并交换返回顺序。按标题一刀切、只丢第一张、只拦一次都会失败。
        install([searchPath: try sameTitleResults(originalFirst: false)])
        page.input = "早餐牛奶"
        XCTAssertTrue(page.submitInput())
        try await checkOnlySibling(canvas, page: page, router: router, query: "早餐牛奶")
        XCTAssertEqual(paths.filter { $0 == parsePath || $0 == searchPath }, [parsePath, searchPath, searchPath])
        XCTAssertEqual(search.history.keywords, ["早餐牛奶", title])
        XCTAssertEqual(clipboard.readCount, 1)
    }

    private func checkOnlySibling(_ canvas: A11yCanvas, page: SearchPageConfig, router: Router, query: String,
                                  file: StaticString = #filePath, line: UInt = #line) async throws {
        let ready = await canvas.wait { nodes in
            page.controller.inFlightCount == 0 && page.controller.snapshot.keyword == query
                && nodes.contains { $0.id.hasPrefix("search.card.") }
        }
        XCTAssertTrue(ready, "搜索未显示商品，实际请求 \(paths)", file: file, line: line)
        XCTAssertEqual(page.controller.snapshot.platform, "taobao", file: file, line: line)
        let cards = A11yTree.elements(canvas.root).filter { node in
            node.isButton && node.label.contains(title) && node.containers.contains { $0.hasPrefix("search.card.") }
        }
        XCTAssertEqual(cards.count, 1, "同名的另一件必须还在\n\(A11yTree.dump(cards))", file: file, line: line)
        let card = try XCTUnwrap(cards.first, file: file, line: line)
        XCTAssertTrue(A11yTree.activate(card), file: file, line: line)
        await canvas.pump(0.2)
        let detail = try XCTUnwrap(router.path.last, file: file, line: line)
        XCTAssertEqual(router.path.map(\.route), ["Search", "ProductDetail"], file: file, line: line)
        XCTAssertEqual(detail.params["product_key"]?.stringValue, siblingKey, file: file, line: line)
        XCTAssertEqual(detail.params["item_ref"]?.stringValue, "ref-sibling", file: file, line: line)
        if detail.route == "ProductDetail" {
            router.close(detail)
        }
    }
}

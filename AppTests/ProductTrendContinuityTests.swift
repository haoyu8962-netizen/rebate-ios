@testable import Couli
import CouliNetwork
import Foundation
import Login
import Product
import ProductSearch
import Router
import Session
import SwiftUI
import Trade
import XCTest

/// 在实际详情页切换采样日，再用购买链路的 CardPatch 写回新价格。
@MainActor
final class ProductTrendContinuityTests: XCTestCase {
    private let suite = "ProductTrendContinuityTests." + UUID().uuidString
    private let trend = """
    {"status":"ok","window_days":30,"start_date":"2026-11-29","source_key":"price_trend.source",
     "mode_price_fen":3699,"points":[{"date":"2026-11-29","final_price_fen":3699},
       {"date":"2026-12-02","final_price_fen":4189},{"date":"2026-12-03","final_price_fen":3699}]}
    """

    private var historyRequests: Int {
        AppStubProtocol.requests.filter { $0.path.hasSuffix("/price-trend") }.count
    }

    private func detail() throws -> (OrdersAppFixture, AppSearch) {
        try A11yTree.enable(self)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        AppStubProtocol.reset()
        let body = ProductVisualCards.envelope(AuthResetRig.card)
        let response = #"{"code":0,"msg":"","data":\#(trend),"trace_id":"trace-history-A"}"#
        AppStubProtocol.install { request in
            .json(status: 200, body: request.path.hasSuffix("/price-trend") ? response : body)
        }
        let fixture = OrdersAppFixture.make(suiteName: suite, defaults: defaults)
        let search = AppSearch(network: fixture.network, config: fixture.config, privacy: fixture.privacy,
                               routing: fixture.routing, restorationDefaults: defaults,
                               credentialsReadable: { fixture.runner.credentialsReadable })
        let router = fixture.routing.router
        router.open(RouteRequest(
            route: "ProductDetail", values: ["platform": .string("taobao"), "product_key": .string("tb:milk")],
            from: .inApp
        ))
        let destination = try XCTUnwrap(router.path.last)
        XCTAssertEqual(destination.route, "ProductDetail")
        addTeardownBlock { @MainActor [suite] in
            router.path.removeAll()
            AppStubProtocol.reset()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default
                .removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        }
        return (fixture, search)
    }

    private func tap(_ name: String, in canvas: A11yCanvas) async throws {
        let identifier = "product.priceTrend." + name
        let found = await canvas.wait { $0.contains { $0.id == identifier && $0.isElement } }
        XCTAssertTrue(found, identifier)
        let button = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.id == identifier }, identifier)
        XCTAssertTrue(A11yTree.activate(button), identifier)
        await canvas.pump()
    }

    private func assertHistory(_ canvas: A11yCanvas, current: String,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let selected = try XCTUnwrap(A11yTree.node("product.priceTrend.selection", in: canvas.root),
                                     "复核时应保留展开的走势", file: file, line: line)
        XCTAssertEqual(selected.label, "12 月 2 日 41.89 元", file: file, line: line)
        let chart = try XCTUnwrap(A11yTree.node("product.priceTrend.chart", in: canvas.root), file: file, line: line)
        XCTAssertEqual(chart.value, selected.label, file: file, line: line)
        XCTAssertTrue(chart.label.contains("当前 " + current), chart.label, file: file, line: line)
        XCTAssertTrue(chart.label.contains("曾为 36.99 元"), chart.label, file: file, line: line)
        XCTAssertEqual(historyRequests, 1, file: file, line: line)
    }

    func testPriceChangeThenMismatchedAndMatchingRefetchesPreserveExpandedDayAndNewQuote() async throws {
        let (fixture, search) = try detail()
        let destination = try XCTUnwrap(fixture.routing.router.path.last)
        let page = search.productPage(destination)
        page.controller.startSeeded(AuthResetRig.card)
        let canvas = A11yCanvas(AnyView(ProductDetailScreen(config: page)), height: 1800)
        defer {
            fixture.routing.router.path.removeAll()
            canvas.close()
        }
        try await tap("toggle", in: canvas)
        try await tap("previous", in: canvas)
        try assertHistory(canvas, current: "46.78 元")
        let model = try XCTUnwrap(page.priceTrend)
        let original = model.state
        page.controller.updateProduct { card in
            CardPatch.bump(CardPatch.apply(card, [
                "availability": "coupon_gone", "price_changed": true, "new_final_price_fen": 5178,
                "new_link_id": "L2", "new_rebate_min_fen": 123, "new_rebate_max_fen": 234,
            ]))
        }
        await canvas.pump()
        let pending = try XCTUnwrap(page.controller.snapshot.product)
        XCTAssertTrue(CardPatch.pricePending(pending))
        XCTAssertTrue(pending["coupon_fen"] is NSNull)
        XCTAssertTrue(pending["price_fen"] is NSNull)
        XCTAssertTrue(pending["est_net_price_fen"] is NSNull)
        XCTAssertTrue(page.controller.canBuy)
        try assertHistory(canvas, current: "51.78 元")
        let fill = CardPatch.fill(expected: CardPatch.revision(pending))
        page.controller.updateProduct { fill($0, AuthResetRig.card) }
        await canvas.pump()
        XCTAssertTrue(CardPatch.pricePending(try XCTUnwrap(page.controller.snapshot.product)))
        try assertHistory(canvas, current: "51.78 元")
        let fresh: TradeObject = ["product_key": "tb:milk", "price_fen": 5678, "coupon_fen": 500,
                                  "final_price_fen": 5178, "link_id": "do-not-use"]
        page.controller.updateProduct { fill($0, fresh) }
        await canvas.pump()
        let updated = try XCTUnwrap(page.controller.snapshot.product)
        XCTAssertEqual(updated["link_id"] as? String, "L2")
        XCTAssertEqual(updated["coupon_fen"] as? Int, 500)
        XCTAssertFalse(CardPatch.pricePending(updated))
        XCTAssertEqual(model.state, original)
        try assertHistory(canvas, current: "51.78 元")
    }

    func testSwitchingAccountWithdrawsTheAlreadyVisibleSelectionWithoutAnotherTap() async throws {
        let (fixture, search) = try detail()
        let destination = try XCTUnwrap(fixture.routing.router.path.last)
        let view = ProductDetailRouteView(destination: destination)
            .environmentObject(search)
            .environmentObject(fixture.login)
        let canvas = A11yCanvas(AnyView(view), height: 1800)
        defer { canvas.close() }
        try await tap("toggle", in: canvas)
        try await tap("previous", in: canvas)
        try assertHistory(canvas, current: "46.78 元")
        XCTAssertEqual(fixture.network.ownershipNow().account, "user-a")
        fixture.network.client.signOut()
        try fixture.tokens.save(access: "at-b", refresh: "rt-b", scope: "full", account: "user-b")
        fixture.login.host.sessionSynced()
        XCTAssertEqual(fixture.network.ownershipNow().account, "user-b")
        await canvas.pump()
        let nodes = A11yTree.nodes(canvas.root)
        XCTAssertFalse(nodes.contains { $0.id == "product.priceTrend.chart" })
        XCTAssertFalse(nodes.contains { $0.id == "product.priceTrend.selection" })
        XCTAssertFalse(nodes.contains { $0.label.contains("41.89 元") || $0.label.contains("36.99 元") })
        XCTAssertEqual(historyRequests, 1, "换号本身也不能触发对旧商品的历史查询")
    }
}

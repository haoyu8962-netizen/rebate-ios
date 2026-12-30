@testable import Couli
import HomeCore
import OrderCore
import Router
import SwiftUI
import XCTest

extension OrderHelpEntryTests {
    /// 订单页对多张同步卡做展示去重，不能让其他页面按平台显示的服务端入口失效。
    func testSearchSlotStillOffersItsOwnPlatformHelpAndSharesDismissal() async throws {
        let page = try await mount(pinned: true, cards: [
            track("taobao", offersHelp: true), track("jd", offersHelp: true),
        ])
        let entry = try await check(page, .card, cards: ["taobao", "jd"])
        let other = entry.inside("pendingTrack.card.taobao") ? "jd" : "taobao"
        let router = page.fixture.routing.router
        router.open(RouteRequest(route: "Search", values: ["platform": .string(other)], from: .inApp))
        let destination = try XCTUnwrap(router.path.last)
        XCTAssertEqual(destination.route, "Search")
        let slot = page.orders.pendingSlot(for: destination, purchase: nil, trade: nil)
        let service = try XCTUnwrap(page.orders.pendingService(destination.id))
        let canvas = A11yCanvas(slot)
        defer { canvas.close() }
        service.refresh(onlyPlatform: other)
        let ready = await canvas.wait { nodes in
            service.inFlight == 0 && nodes.contains { $0.id == "pendingTrack.claim" }
        }
        XCTAssertTrue(ready)
        XCTAssertEqual(service.state.cards.map(\.platform), [other])
        let elements = A11yTree.elements(canvas.root)
        let help = elements.filter { $0.isButton && $0.label == "订单帮助" }
        XCTAssertEqual(help.count, 1)
        let button = try XCTUnwrap(help.first)
        XCTAssertTrue(button.inside("pendingTrack.card." + other))
        try followHelp(button, on: page)
        guard router.path.last?.route == "Help" else { return XCTFail("没有打开帮助") }
        router.path.removeLast()
        XCTAssertEqual(router.path.last?.id, destination.id)
        let close = try XCTUnwrap(A11yTree.node("pendingTrack.close", in: canvas.root))
        XCTAssertTrue(A11yTree.activate(close))
        let list = try self.service(page)
        await waitUntil("发起页关卡后订单列表应只剩另一个平台") {
            service.inFlight == 0 && service.state.cards.isEmpty && list.state.cards.count == 1
        }
        XCTAssertFalse(list.state.cards.contains { $0.platform == other })
        XCTAssertEqual(list.state.cards.first?.claimEntry, true)
    }
}

@MainActor
final class OrderHelpHomeEntryTests: HomeAppTestCase {
    func testBundledHomeOrderHelpKeepsItsCopyAndDestination() async throws {
        script.fail("GET /v1/pages/home", 30701)
        let fixture = make(account: nil, variant: .release)
        await fixture.launch()
        fixture.clock.advance(1500)
        await fixture.controller.whenIdle()
        XCTAssertEqual(fixture.controller.state.source, .bundled)
        let entries = fixture.controller.state.sections.flatMap(\.items).filter { $0.title == "订单帮助" }
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertNil(entry.subtitle)
        XCTAssertEqual(entry.spokenName, "订单帮助")
        let tap = try XCTUnwrap(entry.tap)
        XCTAssertEqual(tap.target.route, "Help")
        XCTAssertTrue(tap.target.params?.isEmpty != false)
        fixture.controller.open(tap)
        XCTAssertEqual(fixture.router.path.last?.route, "Help")
        XCTAssertEqual(fixture.router.path.last?.params, [:])
        XCTAssertTrue(requests("POST", "/v1/orders/claims").isEmpty)
    }

    func testConfiguredLegacyCardIsStillProjectedToHelpBeforeRouter() async throws {
        let section = HomeAppSamples.activity("orders_article", action: ["route": "FindOrder"])
        let fixture = make(port: TestHomePort(page: ["page_key": "home", "version": 36, "sections": [section]]))
        await fixture.launch()
        let item = try XCTUnwrap(fixture.controller.state.section("orders_article")?.items.first)
        XCTAssertEqual(item.title, "订单帮助")
        XCTAssertNil(item.subtitle)
        XCTAssertEqual(item.spokenName, "订单帮助")
        let tap = try XCTUnwrap(item.tap)
        XCTAssertEqual(tap.target.route, "Help")
        fixture.controller.open(tap)
        XCTAssertEqual(fixture.router.path.last?.route, "Help")
        XCTAssertEqual(fixture.router.path.last?.params, [:])
    }
}

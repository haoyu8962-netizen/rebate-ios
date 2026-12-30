import ClientCore
@testable import Couli
import CouliNetwork
import CryptoKit
import Foundation
import HomeCore
import ProductSearch
import Router
import UIKit
import XCTest

@MainActor
final class PlacementControllerTests: HomeAppTestCase {
    private typealias Object = [String: Any]
    private let end = "2026-10-10T12:00:04+08:00"

    private func service(_ title: String, _ route: String, _ fields: Object = [:]) -> Object {
        let hash = String(repeating: "a", count: 64)
        let base: Object = [
            "title": title, "action": ["route": route],
            "icon": ["url": "https://img.example.test/\(hash).png", "sha256": hash],
        ]
        return base.merging(fields) { _, next in next }
    }

    private func grid(_ version: Int = 210) -> Object {
        let entries: [Object] = [
            service("签到说明", "Help", ["end_at": end]),
            service("帮助中心", "Help", ["badge": ["kind": "text", "text": "新", "expire_at": end]]),
            service("提现", "Withdraw"),
            service("外部链接", "ExternalPage", [
                "action": ["route": "ExternalPage", "params": ["url": "https://example.com/"]],
            ]),
            service("未授权", "WebPage", [
                "action": ["route": "WebPage", "params": ["url": "https://example.invalid/"]],
            ]),
        ]
        let section: Object = [
            "id": "more_services", "type": "icon_grid", "version": 1, "props": ["columns": 4],
            "data_source": ["kind": "static", "items": entries],
        ]
        return ["page_key": "me", "version": version, "sections": [section]]
    }

    private func mount(_ fixture: HomeAppFixture) async -> UUID {
        await fixture.launch()
        _ = fixture.routing.selectTab(.me)
        await settle()
        fixture.port.set(grid())
        return fixture.router.tabRoot.id
    }

    func testExpiryAndBadgeUseClockAndStaleTapIsRejected() async throws {
        let fixture = make()
        let id = await mount(fixture)
        let controller = PlacementController(dedupe: CardErrorDedupeBox())
        await controller.load(home: fixture.home, destination: id, slot: .me)
        let page = try XCTUnwrap(controller.page)
        let items = page.visible(at: controller.now)
        XCTAssertEqual(items.map(\.id), [0, 1])
        XCTAssertTrue(page.problems.contains("invalid_target"))
        XCTAssertTrue(fixture.events.events.contains { $0.name == "sdui_card_error" && $0.page == "Me" })
        let calls = fixture.port.calls.count
        XCTAssertEqual(items.last?.badge(at: controller.now), .text("新"))
        controller.exposure(1, in: page, home: fixture.home)
        controller.exposure(1, in: page, home: fixture.home)
        XCTAssertEqual(fixture.events.events.filter { $0.spm == "me.more_services.1" }.count, 1)
        fixture.clock.advance(4000)
        XCTAssertEqual(page.visible(at: controller.now).map(\.id), [1])
        XCTAssertNil(items.last?.badge(at: controller.now))
        XCTAssertEqual(fixture.port.calls.count, calls)
        controller.tap(items.first, in: page, home: fixture.home)
        XCTAssertTrue(fixture.router.path.isEmpty)
        controller.tap(items.last, in: page, home: fixture.home)
        XCTAssertEqual(fixture.router.path.last?.route, "Help")
    }

    func testCacheIsIsolatedShownDuringReadAndRemovedOnUnpublish() async throws {
        let fixture = make()
        let id = await mount(fixture)
        let home = fixture.home
        let key = try XCTUnwrap(home.controller.identity.lkgScope)
        let before = fixture.storage.lkg.read(key)
        let controller = PlacementController(dedupe: CardErrorDedupeBox())
        await controller.load(home: home, destination: id, slot: .me)
        XCTAssertEqual(controller.page?.version, 210)
        XCTAssertNotNil(fixture.storage.lkg.read(key.placement(.me)))
        XCTAssertNil(fixture.storage.lkg.read(key.placement(.search)))
        XCTAssertEqual(fixture.storage.lkg.read(key), before)
        controller.reset()
        fixture.port.set(result: HomeAppSamples.failure(30701))
        fixture.port.hold()
        let calls = fixture.port.calls.count
        let pending = Task { await controller.load(home: home, destination: id, slot: .me) }
        await waitUntil("请求没有发出") { fixture.port.calls.count > calls }
        XCTAssertEqual(controller.page?.version, 210)
        fixture.port.release()
        await pending.value
        XCTAssertNil(controller.page)
        XCTAssertNil(fixture.storage.lkg.read(key.placement(.me)))
        XCTAssertEqual(fixture.storage.lkg.read(key), before)
    }

    func testSwitchAccountCannotPublishOldGridOrKeepOldCache() async throws {
        let fixture = make()
        let id = await mount(fixture)
        let home = fixture.home
        let key = try XCTUnwrap(home.controller.identity.lkgScope?.placement(.me))
        let controller = PlacementController(dedupe: CardErrorDedupeBox())
        await controller.load(home: home, destination: id, slot: .me)
        XCTAssertNotNil(fixture.storage.lkg.read(key))
        let prior = try XCTUnwrap(controller.page)
        fixture.port.set(grid(211))
        fixture.port.hold()
        let calls = fixture.port.calls.count
        let late = Task { await controller.load(home: home, destination: id, slot: .me) }
        await waitUntil("第二次请求未发出") { fixture.port.calls.count > calls }
        try fixture.switchAccount(to: "user-b")
        await fixture.waitForController(account: "user-b", level: .member)
        fixture.port.release()
        await late.value
        XCTAssertNil(fixture.storage.lkg.read(key))
        XCTAssertFalse(controller.belongs(to: home.controller.id))
        XCTAssertNotEqual(controller.page?.version, 211)
        controller.tap(prior.items.first, in: prior, home: home)
        XCTAssertTrue(fixture.router.path.isEmpty)
    }

    func testBasicModeAndWrongDestinationNeverSend() async {
        let fixture = make(account: nil, decision: "basic_mode")
        let id = await mount(fixture)
        let count = fixture.port.calls.count
        let controller = PlacementController(dedupe: CardErrorDedupeBox())
        await controller.load(home: fixture.home, destination: id, slot: .me)
        await controller.load(home: fixture.home, destination: UUID(), slot: .me)
        XCTAssertNil(controller.page)
        XCTAssertEqual(count, fixture.port.calls.count)
    }

    func testSearchPoolKeepsIndependentOrderAndNoDiskCopy() async throws {
        let fixture = make()
        await fixture.launch()
        fixture.open("Search")
        let id = try XCTUnwrap(fixture.router.path.last?.id)
        let section: Object = [
            "id": "search_top", "type": "product_scroll", "version": 1, "ad_label": "推广",
            "data_source": ["kind": "product_pool", "pool_id": "top", "limit": 2],
        ]
        fixture.port.set(["page_key": "search", "version": 224, "sections": [section]])
        fixture.port.set(items: { _, _ in HomeAppSamples.products(["tb:two", "tb:one", "tb:extra"]) })
        let key = try XCTUnwrap(fixture.controller.identity.lkgScope)
        let controller = PlacementController(dedupe: CardErrorDedupeBox())
        await controller.load(home: fixture.home, destination: id, slot: .search)
        let page = try XCTUnwrap(controller.page)
        XCTAssertEqual(page.items.compactMap { $0.product?.fields["product_key"]?.stringValue }, ["tb:two", "tb:one"])
        XCTAssertEqual(page.items.map(\.adLabel), ["推广", "推广"])
        XCTAssertNil(fixture.storage.lkg.read(key.placement(.search)))
        XCTAssertEqual(fixture.port.itemCalls.last, "search_top|")
    }

    func testFailureClearsVisibleServicesAndRateLimitBlocksFurtherCalls() async {
        let fixture = make()
        let id = await mount(fixture)
        let controller = PlacementController(dedupe: CardErrorDedupeBox())
        await controller.load(home: fixture.home, destination: id, slot: .me)
        XCTAssertNotNil(controller.page)
        fixture.port.set(result: HomeAppSamples.failure(42901))
        await controller.load(home: fixture.home, destination: id, slot: .me)
        XCTAssertNil(controller.page)
        let calls = fixture.port.calls.count
        await controller.load(home: fixture.home, destination: id, slot: .me)
        XCTAssertEqual(fixture.port.calls.count, calls)
    }
}

@MainActor
final class PlacementImageTests: XCTestCase {
    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func png(_ length: CGFloat) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: length, height: length)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    func testRasterDigestAndSizeAreBothRequired() {
        let data = png(120)
        let small = png(60)
        XCTAssertNotNil(PlacementImage.decode(data, digest: digest(data), vector: false))
        XCTAssertNil(PlacementImage.decode(data, digest: digest(small), vector: false))
        XCTAssertNil(PlacementImage.decode(small, digest: digest(small), vector: false))
    }

    func testGridVectorIsRenderedButExternalContentNeverLoads() {
        func svg(_ node: String) -> Data {
            let root = #"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="120" viewBox="0 0 120 120">"#
            return Data((root + node + "</svg>").utf8)
        }
        let data = svg(#"<circle cx="60" cy="60" r="52" fill="orange"/>"#)
        XCTAssertNotNil(PlacementImage.decode(data, digest: digest(data), vector: true))
        let other = svg(#"<image href="https://assets.example.invalid/remote.png"/>"#)
        XCTAssertNil(PlacementImage.decode(other, digest: digest(other), vector: true))
    }
}

@MainActor
final class HomeAppProductSessionTests: HomeAppTestCase {
    private func stop(_ session: ProductSession, _ key: String) throws {
        session.record(try XCTUnwrap(ProductStop(reason: .offShelf, platform: "taobao", productKey: key,
                                                 title: "nuts", duringPurchase: true)))
    }

    func testHomeRebuildProjectsCurrentPriceButKeepsIdentityAndOrigin() async throws {
        let app = make()
        let session = ProductSession()
        app.home.connect(products: session)
        app.port.set(TestHomePort.page(version: 4, ids: [], extra: [HomeAppSamples.pool]))
        app.port.set(items: { _, _ in HomeAppSamples.products(["tb:one", "tb:two"]) })
        await app.launch()
        let tap = try XCTUnwrap(app.controller.state.section("scroll")?.items.first?.tap)
        try stop(session, "tb:one")
        session.reprice([
            "platform": "taobao", "product_key": "tb:two", "quoted_at": "2026-12-10T08:30:00Z",
            "final_price_fen": 1550, "link_id": "do-not-use", "item_ref": "different",
        ])
        let rows = try XCTUnwrap(app.controller.state.section("scroll")?.items)
        XCTAssertEqual(rows.map(\.id), ["2"])
        let fields = try XCTUnwrap(rows.first?.product?.fields)
        XCTAssertEqual(fields["final_price_fen"], .integer(1550))
        XCTAssertEqual(fields["item_ref"]?.stringValue, "v1.tb:two.sig")
        XCTAssertEqual(fields["link_id"]?.stringValue, "link.1")
        app.controller.open(tap)
        XCTAssertTrue(app.router.path.isEmpty)
        XCTAssertEqual(app.port.itemCalls, ["scroll|"])
    }

    func testPlacementDropsStoppedTapBeforeRedrawAndRetainsIndependentSlot() async throws {
        let app = make()
        let session = ProductSession()
        app.home.connect(products: session)
        await app.launch()
        app.open("Search")
        let id = try XCTUnwrap(app.router.path.last?.id)
        let section: [String: Any] = [
            "id": "search_top", "type": "product_scroll", "version": 1, "ad_label": "推广",
            "data_source": ["kind": "product_pool", "pool_id": "top", "limit": 2],
        ]
        app.port.set(["page_key": "search", "version": 224, "sections": [section]])
        app.port.set(items: { _, _ in HomeAppSamples.products(["tb:one", "tb:two"]) })
        let controller = PlacementController(dedupe: CardErrorDedupeBox())
        await controller.load(home: app.home, destination: id, slot: .search)
        let old = try XCTUnwrap(controller.page)
        let first = try XCTUnwrap(old.items.first)
        try stop(session, "tb:one")
        controller.tap(first, in: old, home: app.home)
        XCTAssertEqual(app.router.path.last?.id, id)
        controller.refresh(app.home)
        XCTAssertEqual(controller.page?.items.map(\.id), [1])
        XCTAssertEqual(controller.page?.items.first?.product?.productKey, "tb:two")
        XCTAssertEqual(controller.page?.problems, [])
        XCTAssertEqual(app.port.itemCalls, ["search_top|"])
    }
}

@MainActor
final class PlacementArtworkTests: XCTestCase {
    func testChangedSlotCannotReuseOldImageAndReorderingKeepsOnlyMatchingSources() {
        var images = PlacementArtwork()
        let old = UIImage()
        let other = UIImage()
        images["old"] = old
        images["same"] = other
        XCTAssertNil(images["replacement"])
        XCTAssertNil(images[nil])
        images.keep(["same", "replacement"])
        XCTAssertNil(images["old"])
        XCTAssertTrue(images["same"] === other)
        images["replacement"] = old
        XCTAssertTrue(images["replacement"] === old)
        images.keep([])
        XCTAssertNil(images["same"])
        XCTAssertNil(images["replacement"])
    }
}

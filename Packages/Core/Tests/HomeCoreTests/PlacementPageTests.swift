import Foundation
@testable import HomeCore
import XCTest

@MainActor
final class PlacementPageTests: XCTestCase {
    private typealias Object = [String: Any]
    private let stamp = "2026-12-25T12:30:00+08:00"
    private let digest = String(repeating: "c", count: 64)

    private func entry(_ title: String = "签到说明", extra: Object = [:]) -> Object {
        let object: Object = [
            "title": title,
            "icon": ["url": "https://media.example.test/icons/\(digest).png", "sha256": digest],
            "action": ["route": "Help", "params": ["article_id": "sign_in_guide"]],
        ]
        return object.merging(extra) { _, new in new }
    }

    private func page(_ items: [Object], slot: PlacementSlot = .me, extra: Object = [:]) throws -> Data {
        let section: Object = [
            "id": slot.id, "type": slot == .me ? "icon_grid" : "banner", "version": 1,
            "data_source": ["kind": "static", "items": items],
        ]
        return try JSONSerialization.data(withJSONObject: [
            "page_key": slot.rawValue, "version": 19, "sections": [section.merging(extra) { _, new in new }],
        ])
    }

    private func read(_ data: Data?, slot: PlacementSlot = .me, now: Int64 = 1) -> PlacementPage? {
        PlacementPage.decode(data, slot: slot, version: "1.0.0", now: now)
    }

    func testExpirationRemovesOneItemAndBothBadgeKindsWithoutAnotherFetch() throws {
        let time = try XCTUnwrap(HomeEntryValue.instant(stamp))
        let data = try page([
            entry("活动", extra: ["end_at": stamp]),
            entry(extra: ["badge": ["kind": "text", "text": "新", "expire_at": stamp]]),
            entry("帮助", extra: ["badge": ["kind": "dot", "expire_at": stamp]]),
        ])
        let config = try XCTUnwrap(read(data, now: time - 1))
        XCTAssertEqual(config.visible(at: time - 1).count, 3)
        XCTAssertEqual(config.nextChange(after: time - 1), time)
        XCTAssertEqual(config.items[1].badge(at: time - 1), .text("新"))
        XCTAssertEqual(config.items[2].badge(at: time - 1), .dot)
        XCTAssertEqual(config.visible(at: time).map(\.title), ["签到说明", "帮助"])
        XCTAssertNil(config.items[1].badge(at: time))
        XCTAssertNil(config.items[2].badge(at: time))
        XCTAssertNil(config.nextChange(after: time))
    }

    func testWrongPageVersionColumnsOrItemCountFallsBack() throws {
        XCTAssertNil(read(nil))
        XCTAssertNil(read(try page([])))
        XCTAssertNil(read(try page([entry()]), slot: .search))
        XCTAssertNil(read(try page([entry()], extra: ["props": ["columns": 5]])))
        XCTAssertNil(read(try page([entry()], extra: ["id": "wallet"])))
        XCTAssertNil(read(try page([entry()], extra: ["version": 2])))
        XCTAssertNil(read(try page([entry()], extra: ["min_app_version": ["ios": "2.0.0"]])))
        XCTAssertNil(read(try page(Array(repeating: entry(), count: 13))))
        XCTAssertEqual(read(try page([entry()], extra: ["props": ["columns": 4]]))?.items.count, 1)
    }

    func testBrokenItemDoesNotInvalidateOtherItemsOrRenumberTheirSlots() throws {
        let asset: Object = ["url": "https://media.example.test/\(digest).svg", "sha256": digest]
        let data = try page([
            entry("错误图标", extra: ["icon": ["url": "https://media.example.test/a.png", "sha256": digest]]),
            entry("未到时间", extra: ["start_at": stamp]),
            entry("错误时间", extra: ["end_at": "2026-12-25T04:30:00Z"]),
            entry("过长徽标", extra: ["badge": ["kind": "text", "text": "新活动"]]),
            entry("错摘要", extra: ["icon": asset.merging(["sha256": "wrong"]) { _, new in new }]),
            entry("帮助", extra: ["icon": asset]),
            entry("外链", extra: ["action": ["route": "ExternalPage"]]),
        ])
        let config = try XCTUnwrap(read(data)).allowing { $0.route == "Help" }
        XCTAssertEqual(config.items.map(\.id), [5])
        XCTAssertEqual(config.items.first?.digest, digest)
        XCTAssertEqual(config.problems, ["invalid_target", "invalid_item", "bad_type"])
    }

    func testPinnedBannerHasIndependentWindowAndAdLabel() throws {
        let time = try XCTUnwrap(HomeEntryValue.instant(stamp))
        let data = try page([
            ["image": "https://media.example.test/poster.png", "action": ["route": "Help"]],
        ], slot: .search, extra: ["end_at": stamp, "ad_label": "推广", "props": ["height_ratio": 0.25]])
        let config = try XCTUnwrap(read(data, slot: .search, now: time - 1))
        XCTAssertEqual(config.kind, .banner)
        XCTAssertEqual(config.ratio, 0.25)
        XCTAssertEqual(config.items.first?.adLabel, "推广")
        XCTAssertEqual(config.nextChange(after: 1), time)
        XCTAssertTrue(config.visible(at: time).isEmpty)
        XCTAssertNil(read(data, slot: .search, now: time))
    }

    func testPinnedProductsStayInServerOrderAndDoNotAdmitUnavailableCards() throws {
        let data = try page([], slot: .search, extra: [
            "type": "product_scroll", "props": ["title": "今日好价", "more_action": ["route": "Help"]],
            "data_source": ["kind": "product_pool", "pool_id": "pool", "limit": 5],
        ])
        let config = try XCTUnwrap(read(data, slot: .search))
        XCTAssertEqual(config.kind, .products)
        XCTAssertEqual(config.more?.route, "Help")
        let rows: [Object] = (0...5).map { index in [
            "title": "牛奶", "product_key": "tb:\(index)", "platform": "taobao", "item_ref": "ref",
            "availability": index == 1 ? "off_shelf" : "ok", "rebate_basis": index == 2 ? "no_rebate" : "normal",
        ] }
        let items = try JSONSerialization.data(withJSONObject: ["items": rows])
        let loaded = try XCTUnwrap(config.withProducts(items, now: 2))
        XCTAssertEqual(loaded.items.map(\.id), [0, 3, 4])
        XCTAssertEqual(loaded.items.first?.target?.route, "ProductDetail")
        XCTAssertEqual(loaded.items.first?.target?.params?["item_ref"]?.stringValue, "ref")
    }
}

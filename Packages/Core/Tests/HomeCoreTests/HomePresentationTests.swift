import Foundation
import Generated
@testable import HomeCore
import XCTest

@MainActor
final class HomePresentationTests: HomeRigTestCase {
    typealias Object = [String: Any]

    private var views: [TrackEvent] {
        rig.events.filter { $0.name == "page_view" }
    }

    private var missing: [TrackEvent] {
        rig.cardErrors.filter { $0.fields["reason"] == .string("block_missing") }
    }

    private func published(_ cards: [Object]) -> Object {
        ["page_key": "home", "ttl_sec": 300, "version": 99, "sections": cards]
    }

    func testPageAppearsOnlyOncePerVisibleRenderEvenWhenMountedBehindAnotherTab() async throws {
        rig.signals.visible = false
        let controller = await show(published([HomeKit.activity("guide", titles: ["帮助"])]))
        let render = controller.state.render
        XCTAssertTrue(views.isEmpty)
        controller.presented(render)
        XCTAssertTrue(views.isEmpty)
        rig.signals.visible = true
        rig.signals.screenReader = true
        controller.presented(render)
        rig.signals.visible = false
        rig.signals.visible = true
        XCTAssertEqual(views.count, 1)
        let event = try XCTUnwrap(views.first)
        XCTAssertEqual(event.page, "Home")
        XCTAssertTrue(event.fields.isEmpty)
        controller.refresh(render)
        await controller.whenIdle()
        XCTAssertNotEqual(controller.state.render, render)
        controller.presented(render)
        XCTAssertEqual(views.count, 1)
        controller.presented(controller.state.render)
        XCTAssertEqual(views.count, 2)
    }

    func testPrefetchOnlyTouchesUniqueFirstScreenImagesWhileActive() async {
        let urls = (0..<12).map { "https://images.example.test/\($0).png" }
        let cards = (0..<4).map { number in
            HomeKit.banner("b\(number)", images: Array(urls[(number * 3)..<(number * 3 + 3)]))
        }
        let basic = await show(published(cards), identity: HomeKit.basic)
        basic.presented(basic.state.render)
        rig.signals.visible = false
        let controller = await show(published(cards))
        controller.presented(controller.state.render)
        XCTAssertTrue(controller.presentation.warming.isEmpty)
        XCTAssertTrue(rig.images.prefetched.isEmpty)
        rig.signals.visible = true
        controller.presented(controller.state.render)
        for task in controller.presentation.warming.values {
            await task.value
        }
        XCTAssertEqual(rig.images.prefetched.sorted(), [0, 1, 3, 4, 6, 7].map { urls[$0] })
        rig.signals.visible = false
        XCTAssertTrue(controller.presentation.warming.isEmpty)
    }

    func testPreviewBasicAndInvalidatedControllersNeverCountRenders() async {
        let json = published([HomeKit.activity("guide", titles: ["帮助"])])
        let basic = await show(json, identity: HomeKit.basic)
        basic.presented(basic.state.render)
        let preview = rig.controller(HomeKit.memberA, preview: true)
        preview.showDraft(HomeVectors.data(json))
        await preview.whenIdle()
        preview.presented(preview.state.render)
        let stale = await show(json)
        stale.invalidate()
        stale.presented(stale.state.render)
        XCTAssertTrue(rig.events.isEmpty)
    }

    func testMalformedCardReportsItsDecodeErrorAndOneMissingBlockAtPresentation() async throws {
        var card = HomeKit.banner("promo")
        card["data_source"] = ["kind": "unregistered"]
        let controller = await show(published([card]))
        XCTAssertEqual(rig.cardErrors.count, 1)
        XCTAssertTrue(missing.isEmpty)
        controller.presented(controller.state.render)
        controller.presented(controller.state.render)
        rig.signals.screenReader = true
        XCTAssertEqual(missing.count, 1)
        let fields = try XCTUnwrap(missing.first).fields
        XCTAssertEqual(fields["type"], .string("banner"))
        XCTAssertEqual(fields["version"], .integer(1))
        XCTAssertEqual(fields["page_version"], .integer(99))
        XCTAssertEqual(fields["schema_version"], .string("1"))
        for key in ["bridge_version", "config_version", "h5_release"] {
            XCTAssertEqual(fields[key], .string("unknown"))
        }
    }

    func testMalformedItemsAreDifferentFromOrdinaryEmptyExpiredAndSkippedBlocks() async {
        var bad = HomeKit.banner("promo")
        bad["data_source"] = ["kind": "static", "items": [["image": "invalid"]]] as Object
        var expired = HomeKit.activity("expired", titles: ["活动"])
        expired["end_at"] = "2026-10-10T12:00:00+08:00"
        var gated = HomeKit.activity("future", titles: ["活动"])
        gated["min_app_version"] = ["ios": "4.0.0"]
        let empty = HomeKit.activity("empty", titles: [])
        let controller = await show(published([bad, expired, gated, empty]))
        controller.presented(controller.state.render)
        XCTAssertEqual(missing.count, 1)
        XCTAssertEqual(missing.first?.fields["type"], .string("banner"))
    }

    func testProductsOnlyCountAsMissingAfterExhaustingUsableFallbacks() async {
        rig.port?.items = { id, cursor in
            switch id {
            case "failed": return .now(HomeKit.failure(50304))
            case "empty": return .now(HomeKit.items(0..<0, next: nil))
            case "retry" where cursor != nil: return .now(HomeKit.items(1..<2, next: nil))
            default:
                let next: Any = id == "retry" ? "next" as Any : NSNull()
                return .now(HomeKit.ok(["items": [["no": "product"]], "next_cursor": next]))
            }
        }
        let controller = await show(published(["failed", "empty", "retry", "invalid"].map { HomeKit.pool($0) }))
        controller.presented(controller.state.render)
        XCTAssertEqual(missing.count, 1)
        XCTAssertEqual(missing.first?.fields["type"], .string("product_scroll"))
        XCTAssertEqual(controller.state.sectionIds, ["retry"])
        XCTAssertEqual(controller.presentation.reportedMissing, ["invalid"])
    }
}

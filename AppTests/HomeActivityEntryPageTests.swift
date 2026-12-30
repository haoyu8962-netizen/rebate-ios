@testable import Couli
import DesignSystem
import Generated
import Home
import HomeCore
import Router
import SwiftUI
import XCTest

/// UI-r4 的首页活动。使用正式首页和路由，素材由本机色块及图片失败信号模拟。
@MainActor
final class HomeActivityEntryPageTests: HomeAppTestCase {
    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
        AppColorBlockImages.install()
    }

    override func tearDown() {
        AppColorBlockImages.uninstall()
        super.tearDown()
    }

    func testBrokenArtworkCannotLeaveAnEmptyLinkAndSiblingStillOpensOriginalTarget() async throws {
        let fixture = try await show()
        let owner = fixture.controller
        let image = try XCTUnwrap(owner.state.section("events")?.items.first?.imageTicket)
        owner.imageLoaded(image, ok: false)
        await owner.whenIdle()
        let canvas = A11yCanvas(AnyView(HomeSduiScreen(controller: owner)), width: 320)
        defer { canvas.close() }
        await canvas.pump(0.8)
        let nodes = A11yTree.elements(canvas.root)
        XCTAssertFalse(nodes.contains { $0.label.contains("春日活动") }, "不能点一张只有灰底的空卡")
        let active = try XCTUnwrap(nodes.first { $0.isButton && $0.label.contains("家庭囤货") })
        XCTAssertGreaterThan(active.frame.width, canvas.window.bounds.width * 0.7, "剩余入口独占一行")
        XCTAssertGreaterThanOrEqual(active.frame.height, CouliHitTarget.minimum)
        XCTAssertTrue(A11yTree.activate(active))
        XCTAssertEqual(fixture.router.path.last?.route, "Search")
        XCTAssertEqual(fixture.router.path.last?.params["q"], .string("纸巾"))
    }

    func testEmptyActivitySectionCollapsesAndRecoversWithOriginalLabelsAndOrder() async throws {
        let fixture = try await show()
        let owner = fixture.controller
        let tickets = try XCTUnwrap(owner.state.section("events")?.items.compactMap(\.imageTicket))
        XCTAssertEqual(tickets.count, 2)
        for ticket in tickets {
            owner.imageLoaded(ticket, ok: false)
        }
        await owner.whenIdle()
        let canvas = A11yCanvas(
            AnyView(HomeSduiScreen(controller: owner)),
            width: 320,
            height: 1440,
            size: .accessibility2
        )
        defer { canvas.close() }
        await canvas.pump(0.8)
        let hidden = A11yTree.elements(canvas.root)
        XCTAssertFalse(hidden.contains { $0.label.contains("活动专区") || $0.label.contains("春日活动") ||
                $0.label.contains("家庭囤货")
        }, "整组不可用时，标题与更多也应消失")
        XCTAssertTrue(hidden.contains { $0.label.contains("测试support") }, "完整的纯文字入口继续可见")
        for ticket in tickets.reversed() {
            owner.imageLoaded(ticket, ok: true)
        }
        await owner.whenIdle()
        await canvas.pump(0.8)
        let nodes = A11yTree.elements(canvas.root)
        let first = try XCTUnwrap(nodes.first { $0.isButton && $0.label.contains("春日活动") })
        let second = try XCTUnwrap(nodes.first { $0.isButton && $0.label.contains("家庭囤货") })
        XCTAssertLessThanOrEqual(first.frame.maxY, second.frame.minY + 1, "大字改成单列，保留下发顺序")
        XCTAssertTrue(second.label.contains("日用百货"))
        XCTAssertTrue(second.label.contains("纸巾组合装"))
        XCTAssertEqual(second.label.components(separatedBy: "推广").count - 1, 1)
        XCTAssertEqual(nodes.filter { $0.isButton && $0.label.contains("家庭囤货") }.count, 1)
    }

    private func show() async throws -> HomeAppFixture {
        let items: [[String: Any]] = [
            ["image": "https://img.example.test/first.png", "alt": "春日活动", "action": ["route": "Help"]],
            ["image": "https://img.example.test/second.png", "title": "家庭囤货", "subtitle": "日用百货",
             "alt": "纸巾组合装", "ad_label": "推广", "action": ["route": "Search", "params": ["q": "纸巾"]]],
        ]
        let events: [String: Any] = [
            "id": "events", "version": 1, "type": "activity_entry",
            "props": ["title": "活动专区", "more_action": ["route": "Help"]],
            "data_source": ["kind": "static", "items": items],
        ]
        let support = HomeAppSamples.activity("support", action: ["route": "Help"])
        let fixture = make(port: TestHomePort(page: TestHomePort.page(version: 56, ids: [], extra: [events, support])))
        await fixture.launch()
        XCTAssertEqual(fixture.controller.state.section("events")?.items.count, 2)
        return fixture
    }
}

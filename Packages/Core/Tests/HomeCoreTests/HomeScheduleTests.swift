import Foundation
@testable import HomeCore
import XCTest

/// BR-TEXT-29。模拟端上时钟与网络、计时器不同步，不需要真机等待排期。
@MainActor
final class HomeScheduleTests: HomeRigTestCase {
    typealias Object = [String: Any]
    private let start = "2026-10-10T12:00:00+08:00"
    private let end = "2026-10-10T12:00:01+08:00"

    func testRefreshDropsOutOfRangeAndInvalidCardsWithoutFetchingPool() async {
        var scheduled = HomeKit.activity("sale", titles: ["今日活动"])
        scheduled["start_at"] = start
        scheduled["end_at"] = end
        var expired = HomeKit.pool("expired")
        expired["end_at"] = start
        var future = HomeKit.pool("future")
        future["start_at"] = end
        var invalid = HomeKit.pool("inverted")
        invalid["start_at"] = end
        invalid["end_at"] = start
        let keep = HomeKit.activity("help", titles: ["帮助"])
        let controller = await show(HomeKit.page(version: 10, [scheduled, expired, future, invalid, keep]))
        XCTAssertEqual(controller.state.sectionIds, ["sale", "help"])
        XCTAssertEqual(controller.state.dropped.map(\.id), ["inverted"])
        XCTAssertEqual(rig.port?.itemCalls, [])
        rig.clock.advance(999)
        XCTAssertEqual(controller.state.sectionIds, ["sale", "help"])
        rig.clock.advance(1)
        XCTAssertEqual(controller.state.sectionIds, ["help"])
        XCTAssertEqual(rig.port?.itemCalls, [])
    }

    func testExpiredItemIsNotClickableBeforeTimerRunsAndOtherSlotsDoNotShift() async throws {
        var section = HomeKit.activity("activities", titles: [])
        let entries: [Object] = [
            ["title": "促销", "action": ["route": "Rules"], "end_at": end],
            ["title": "帮助", "action": ["route": "Help"]],
        ]
        section["data_source"] = ["kind": "static", "items": entries] as Object
        let controller = await show(HomeKit.page(version: 11, [section]))
        let first = try XCTUnwrap(controller.state.section("activities")?.items.first?.tap)
        let last = try XCTUnwrap(controller.state.section("activities")?.items.last?.tap)
        XCTAssertEqual(last.slot, 2)
        rig.clock.jump(1000)
        controller.open(first)
        XCTAssertTrue(rig.opened.isEmpty)
        controller.signalsChanged()
        XCTAssertEqual(controller.state.section("activities")?.items.compactMap(\.tap), [last])
        controller.open(last)
        XCTAssertEqual(rig.opened, [last])
    }

    func testLatePoolCannotReviveExpiredCardOrContinuePagination() async {
        let hold = Hold()
        rig.port?.items = { _, _ in .held(hold) }
        var section = HomeKit.pool("pool")
        section["end_at"] = end
        rig.port?.setPage(HomeKit.ok(HomeKit.page(version: 12, [section])))
        let controller = rig.controller(HomeKit.memberA)
        controller.start()
        await waitFor("商品池请求已发出") { hold.entered }
        rig.clock.advance(1000)
        hold.release(HomeKit.items(0..<0, next: "page2"))
        await controller.whenIdle()
        XCTAssertEqual(controller.state.sectionIds, [])
        XCTAssertNil(controller.sectionItems["pool"])
        XCTAssertEqual(rig.port?.itemCalls, ["pool|"])
    }

    func testPopupReadsAlternativeNameAndDismissesAtItemDeadline() async throws {
        var section = HomeKit.popup()
        var props = try XCTUnwrap(section["props"] as? Object)
        props["alt"] = "查看双十一活动"
        section["props"] = props
        let item: Object = ["action": ["route": "Help"], "end_at": end]
        section["data_source"] = ["kind": "static", "items": [item]] as Object
        let controller = await show(HomeKit.page(version: 13, [section]))
        let popup = try XCTUnwrap(controller.state.popup)
        XCTAssertEqual(popup.alt, "查看双十一活动")
        controller.popupShown(popup.ticket)
        rig.clock.advance(1000)
        XCTAssertNil(controller.state.popup)
        controller.tapPopup(popup.ticket)
        XCTAssertTrue(rig.opened.isEmpty)
        XCTAssertEqual(rig.prefs.shownToday(sectionId: "popup", nowMs: rig.clock.now), 1)
    }

    func testPopupCannotOutliveItsDailyWindow() async throws {
        let section = HomeKit.popup(window: ["12:00", "12:01"])
        let controller = await show(HomeKit.page(version: 14, [section]))
        let popup = try XCTUnwrap(controller.state.popup)
        rig.clock.advance(59_999)
        XCTAssertNotNil(controller.state.popup)
        rig.clock.advance(1)
        XCTAssertNil(controller.state.popup)
        controller.popupShown(popup.ticket)
        XCTAssertEqual(rig.prefs.shownToday(sectionId: "popup", nowMs: rig.clock.now), 0)
    }
}

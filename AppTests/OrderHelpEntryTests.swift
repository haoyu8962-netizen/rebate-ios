@testable import Couli
import OrderCore
import Orders
import Router
import SwiftUI
import UIKit
import XCTest

/// app-order-list 第 48 行、BR-ATTR-17 X-8、12 月 18 日改为「订单帮助」。
/// 仅限制订单列表的呈现，不改服务端资格、卡顺序、尝试或其他页面的入口。
@MainActor
final class OrderHelpEntryTests: OrderVisualTestCase {
    func testNoCardsOffersOneTitleHelpOpeningHelp() async throws {
        let page = try await mount(pinned: false)
        let help = try await check(page, .title, cards: [])
        try followHelp(help, on: page)
    }

    func testLoadedOrdersWithCardAlsoKeepOneHelp() async throws {
        let page = try await mount(pinned: true, cards: [track("taobao", offersHelp: true)], content: true)
        let help = try await check(page, .card, cards: ["taobao"], phase: .content)
        XCTAssertNotNil(page.probes["order.card.A"])
        try followHelp(help, on: page)
    }

    func testPinnedOnlySurvivesFilteringAndSubmittedSearch() async throws {
        let page = try await mount(pinned: true)
        try await check(page, .pinned, cards: [])
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        XCTAssertTrue(controller.setPlatform("jd"))
        try await check(page, .pinned, cards: [])
        controller.updateSearchText("茶杯")
        XCTAssertTrue(controller.submitSearch())
        let help = try await check(page, .pinned, cards: [])
        XCTAssertEqual(controller.snapshot.query.keyword, "茶杯")
        XCTAssertEqual(OrderVisualStub.orderRequests.last?.query["q"], "茶杯")
        try followHelp(help, on: page)
    }

    func testNonOfferingCardAndPreviouslyDismissedCardDoNotSuppressTitle() async throws {
        let page = try await mount(pinned: false, cards: [
            track("taobao", offersHelp: false), track("jd", offersHelp: true, closed: true),
        ])
        let help = try await check(page, .title, cards: ["taobao"])
        try followHelp(help, on: page)
    }

    func testLaterOfferingCardReplacesTitleAndOpensUnparameterizedHelp() async throws {
        let page = try await mount(pinned: false, cards: [
            track("taobao", offersHelp: false), track("jd", offersHelp: true),
        ])
        let help = try await check(page, .card, cards: ["taobao", "jd"])
        XCTAssertTrue(help.inside("pendingTrack.card.jd"), "不应把入口搬到不符合条件的首卡")
        try followHelp(help, on: page)
    }

    func testOnlyCardHelpOverridesPinnedAndDismissalRestoresPinned() async throws {
        let page = try await mount(pinned: true, cards: [
            track("taobao", offersHelp: true), track("jd", offersHelp: false),
        ])
        try await check(page, .card, cards: ["taobao", "jd"])
        XCTAssertEqual(page.orders.listConfig?.controller.snapshot.claimPinned, true)
        try await dismiss("taobao", in: page)
        let help = try await check(page, .pinned, cards: ["jd"])
        XCTAssertEqual(OrderVisualStub.orderRequests.count, 1, "关卡无需重查订单")
        try followHelp(help, on: page)
    }

    func testTwoOfferingCardsKeepOneHelpAndMoveItToTheSurvivingCard() async throws {
        let page = try await mount(pinned: false, cards: [
            track("taobao", offersHelp: true), track("jd", offersHelp: true),
        ])
        let first = try await check(page, .card, cards: ["taobao", "jd"])
        let pending = try service(page)
        XCTAssertEqual(pending.state.cards.filter(\.claimEntry).count, 2, "两张卡都保留服务端资格")
        // 规则没指定多张合格卡之间的优先级，关闭实际承载入口的那一张。
        let closing = first.inside("pendingTrack.card.taobao") ? "taobao" : "jd"
        let survivor = closing == "taobao" ? "jd" : "taobao"
        try await dismiss(closing, in: page)
        let remaining = try await check(page, .card, cards: [survivor])
        XCTAssertTrue(remaining.inside("pendingTrack.card." + survivor))
        try await dismiss(survivor, in: page)
        let title = try await check(page, .title, cards: [])
        try followHelp(title, on: page)
    }

    func testRefreshOnlyPendingTracksShowsAndRemovesHelpWithoutReloadingOrders() async throws {
        let page = try await mount(pinned: true)
        try await check(page, .pinned, cards: [])
        let pending = try service(page)
        let offered = track("jd", offersHelp: true)
        OrderVisualStub.update { $0.pendingTracks = [offered] }
        pending.refresh()
        try await check(page, .card, cards: ["jd"])
        let notOffered = track("jd", offersHelp: false)
        OrderVisualStub.update { $0.pendingTracks = [notOffered] }
        pending.refresh()
        try await check(page, .pinned, cards: ["jd"])
        XCTAssertEqual(pending.state.cards.first?.claimEntry, false)
        XCTAssertEqual(OrderVisualStub.orderRequests.count, 1)
    }

    func testShareShowsTitleWhileSelfCardAndPinnedConditionAreRetained() async throws {
        let page = try await mount(pinned: true, cards: [track("taobao", offersHelp: true)])
        try await check(page, .card, cards: ["taobao"])
        let controller = try XCTUnwrap(page.orders.listConfig?.controller)
        XCTAssertTrue(controller.setScope("share"))
        try await check(page, .title, cards: [], scope: "share")
        XCTAssertFalse(controller.snapshot.claimPinned)
        XCTAssertTrue(controller.setScope("self"))
        try await check(page, .card, cards: ["taobao"])
        XCTAssertTrue(controller.snapshot.claimPinned)
        try await dismiss("taobao", in: page)
        try await check(page, .pinned, cards: [])
    }

    func testShareFirstUsesTitleEvenWithPinnedPayloadAndOfferingSelfCard() async throws {
        let page = try await mount(pinned: true, cards: [track("jd", offersHelp: true)], scope: "share")
        let title = try await check(page, .title, cards: [], scope: "share")
        XCTAssertFalse(try XCTUnwrap(page.orders.listConfig?.controller.snapshot.claimPinned))
        try followHelp(title, on: page)
    }

    func testDismissalOnlyHidesOneAttemptAndNewAttemptCanOfferHelpAgain() async throws {
        let original = track("jd", offersHelp: true)
        let page = try await mount(pinned: false, cards: [original])
        try await check(page, .card, cards: ["jd"])
        try await dismiss("jd", in: page)
        try await check(page, .title, cards: [])
        let pending = try service(page)
        pending.refresh()
        try await check(page, .title, cards: [])
        let next = track("jd", offersHelp: true, attempt: "02")
        OrderVisualStub.update { $0.pendingTracks = [next] }
        pending.refresh()
        let help = try await check(page, .card, cards: ["jd"])
        XCTAssertEqual(pending.state.cards.first?.attemptId, "att-jd-02")
        try followHelp(help, on: page)
    }
}

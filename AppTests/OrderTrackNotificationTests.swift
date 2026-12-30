@testable import Couli
import Foundation
import OrderCore
import Orders
import UIKit
import XCTest

/// 复用订单帮助用例的多平台样例，通知资格与订单帮助入口分别判定。
extension OrderHelpEntryTests {
    func testNotificationMovesWithVisibleCardsWhileHelpStaysOnItsOwnPlatform() async throws {
        let scene = try TrackNotificationFixture(self, rows: [
            track("taobao", offersHelp: false), track("jd", offersHelp: true), track("pdd", offersHelp: false),
        ])
        defer { scene.close() }
        try await scene.check(["taobao", "jd", "pdd"], notification: "taobao")
        let help = scene.elements.filter { $0.isButton && $0.id == "pendingTrack.claim" }
        XCTAssertEqual(help.count, 1)
        XCTAssertTrue(try XCTUnwrap(help.first).inside("pendingTrack.card.jd"))
        let old = try scene.orders.ticket(for: XCTUnwrap(scene.orders.state.cards.first))
        scene.assertUnused()
        try scene.activate("pendingTrack.close", on: "taobao")
        try await scene.check(["jd", "pdd"], notification: "jd")
        scene.orders.requestNotification(old)
        await scene.canvas.pump()
        scene.assertUnused()
        // 本地关闭记录已生效，服务端仍回旧快照。首个可见平台仍是京东。
        scene.orders.refresh()
        try await scene.check(["jd", "pdd"], notification: "jd")
        try scene.activate("pendingTrack.close", on: "jd")
        try await scene.check(["pdd"], notification: "pdd")
        try scene.activate("pendingTrack.close", on: "pdd")
        try await scene.check([], notification: nil)
        try scene.assertDismissed(["taobao", "jd", "pdd"])
        XCTAssertEqual(scene.ports.calls.filter { $0.operationId == "listOrders" }.count, 1)
        scene.assertUnused()
    }

    func testNotificationIgnoresDismissedLeadingTrackAndRechecksReorderedButton() async throws {
        let first = track("jd", offersHelp: false)
        let second = track("taobao", offersHelp: true)
        let hidden = track("pdd", offersHelp: true, closed: true)
        let scene = try TrackNotificationFixture(self, rows: [hidden, first, second])
        defer { scene.close() }
        try await scene.check(["jd", "taobao"], notification: "jd")
        let old = try scene.orders.ticket(for: XCTUnwrap(scene.orders.state.cards.first))
        scene.ports.rows = [hidden, second, first]
        scene.orders.refresh()
        try await scene.check(["taobao", "jd"], notification: "taobao")
        XCTAssertTrue(scene.orders.state.cards.contains { $0.key == old.card.key }, "旧卡仍在但已不再是首卡")
        scene.orders.requestNotification(old)
        await scene.canvas.pump()
        scene.assertUnused()
        try scene.activate("pendingTrack.notify", on: "taobao")
        await scene.expectDecision(PendingTrackRaw.granted)
        try await scene.check(["taobao", "jd"], notification: nil)
        scene.orders.requestNotification(old)
        await scene.canvas.pump()
        XCTAssertEqual(scene.ports.requests, 1)
    }

    func testNotificationRemovalAndReappearanceRetiresOldCallbackForSameAttempt() async throws {
        let first = track("taobao", offersHelp: true)
        let second = track("jd", offersHelp: false)
        let scene = try TrackNotificationFixture(self, rows: [first, second])
        defer { scene.close() }
        try await scene.check(["taobao", "jd"], notification: "taobao")
        let old = try scene.orders.ticket(for: XCTUnwrap(scene.orders.state.cards.first))
        scene.ports.rows = [second]
        scene.orders.refresh()
        try await scene.check(["jd"], notification: "jd")
        scene.ports.rows = [first, second]
        scene.orders.refresh()
        try await scene.check(["taobao", "jd"], notification: "taobao")
        XCTAssertEqual(scene.orders.state.cards.first?.key, old.card.key)
        scene.orders.requestNotification(old)
        await scene.canvas.pump()
        scene.assertUnused()
        try scene.activate("pendingTrack.notify", on: "taobao")
        await scene.expectDecision(PendingTrackRaw.granted)
        try await scene.check(["taobao", "jd"], notification: nil)
    }

    func testNotificationIsAbsentAfterEachSystemDecisionAndLateButtonsCannotApply() async throws {
        let scene = try TrackNotificationFixture(self, rows: [
            track("taobao", offersHelp: true), track("jd", offersHelp: false),
        ])
        defer { scene.close() }
        for decision in [PendingTrackRaw.granted, PendingTrackRaw.denied, PendingTrackRaw.systemDefault] {
            scene.hub.notification = PendingTrackRaw.notDetermined
            try await scene.check(["taobao", "jd"], notification: "taobao")
            let old = try scene.orders.ticket(for: XCTUnwrap(scene.orders.state.cards.first))
            scene.hub.notification = decision
            // 在界面尚未来得及重画时执行旧按钮，仍须按最新决定复核。
            scene.orders.requestNotification(old)
            try await scene.check(["taobao", "jd"], notification: nil)
            scene.assertUnused()
        }
    }

    func testProductNotificationUsesOnlyItsOwnPlatformAndDenialAppliesToAllPages() async throws {
        let scene = try TrackNotificationFixture(self, rows: [
            track("taobao", offersHelp: false), track("jd", offersHelp: true),
        ])
        defer { scene.close() }
        try await scene.check(["taobao", "jd"], notification: "taobao")
        let oldList = try scene.orders.ticket(for: XCTUnwrap(scene.orders.state.cards.first))
        try scene.showProduct("jd")
        try await scene.check(["jd"], notification: "jd")
        let product = try XCTUnwrap(scene.slot)
        let oldProduct = try product.ticket(for: XCTUnwrap(product.state.cards.first))
        XCTAssertFalse(scene.orders.displayed)
        scene.orders.requestNotification(oldList)
        product.requestNotification(oldList)
        await scene.canvas.pump()
        scene.assertUnused()
        scene.ports.decision = PendingTrackRaw.denied
        try scene.activate("pendingTrack.notify", on: "jd")
        await scene.expectDecision(PendingTrackRaw.denied)
        try await scene.check(["jd"], notification: nil)
        scene.backToOrders()
        try await scene.check(["taobao", "jd"], notification: nil)
        // 重新读取系统状态仍未决定时，设备上“点过”的记录本身也应足以阻止二次申请。
        scene.hub.notification = PendingTrackRaw.notDetermined
        product.requestNotification(oldProduct)
        scene.orders.requestNotification(oldList)
        scene.ports.rows = [track("pdd", offersHelp: false, attempt: "02")]
        scene.orders.refresh()
        try await scene.check(["pdd"], notification: nil)
        XCTAssertEqual(scene.ports.requests, 1)
        XCTAssertEqual(scene.ports.prompts, 1)
    }

    func testProductClosingItsOnlyVisibleTrackDoesNotRevealAnotherPlatformsNotification() async throws {
        let scene = try TrackNotificationFixture(self, rows: [
            track("taobao", offersHelp: true), track("jd", offersHelp: false),
        ])
        defer { scene.close() }
        try await scene.check(["taobao", "jd"], notification: "taobao")
        try scene.showProduct("jd")
        try await scene.check(["jd"], notification: "jd")
        try scene.activate("pendingTrack.close", on: "jd")
        try await scene.check([], notification: nil)
        try scene.assertDismissed(["jd"])
        scene.backToOrders()
        try await scene.check(["taobao"], notification: "taobao")
        scene.assertUnused()
        try scene.activate("pendingTrack.notify", on: "taobao")
        await scene.expectDecision(PendingTrackRaw.granted)
        try scene.showProduct("taobao")
        try await scene.check(["taobao"], notification: nil)
        XCTAssertEqual(scene.ports.requests, 1)
    }

    func testNotificationWaitingForStatusCannotPromptAfterSwitchToShare() async throws {
        let scene = try TrackNotificationFixture(self, rows: [
            track("taobao", offersHelp: false), track("jd", offersHelp: true),
        ])
        defer { scene.close() }
        try await scene.check(["taobao", "jd"], notification: "taobao")
        scene.ports.shouldWait = true
        try scene.activate("pendingTrack.notify", on: "taobao")
        await waitUntil("权限替身没有收到状态核对") { scene.ports.waiting != nil }
        XCTAssertTrue(scene.hub.pushRowUsed)
        try await scene.check(["taobao", "jd"], notification: nil)
        XCTAssertTrue(scene.page.controller.setScope("share"))
        await waitUntil("待跟单卡没有离开显示位置") { !scene.orders.displayed }
        scene.ports.finishWaiting()
        await waitUntil("权限替身未退出") { scene.ports.completed == 1 }
        XCTAssertEqual(scene.ports.prompts, 0)
        XCTAssertTrue(scene.page.controller.setScope("self"))
        try await scene.check(["taobao", "jd"], notification: nil)
        XCTAssertEqual(scene.ports.requests, 1)
    }
}

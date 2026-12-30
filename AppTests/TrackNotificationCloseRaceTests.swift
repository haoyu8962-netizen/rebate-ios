@testable import Couli
import CouliNetwork
import Foundation
import OrderCore
import XCTest

/// 保留原有权限替身的两次复核，仅在第二次检查前插入另一页同步记下的关闭。
@MainActor
private final class TrackCloseBeforePrompt: PendingTrackEnv {
    let ports: TrackNotificationPorts
    var closing: String?
    private(set) var checks: [Bool] = []

    init(_ ports: TrackNotificationPorts) {
        self.ports = ports
    }

    var requestedBefore: Bool {
        ports.requestedBefore
    }

    func currentOwner() -> OrderOwner {
        ports.currentOwner()
    }

    func isCurrent(_ owner: OrderOwner) -> Bool {
        ports.isCurrent(owner)
    }

    func requestPush(isValid: @escaping @MainActor () -> Bool) async {
        await ports.requestPush { [self] in
            if checks.count == 1, let closing {
                ports.hub.markClosed(closing)
            }
            // 两步均在主线程同步执行。原页有可能尚未重画，不能等重画之后才拦截。
            let valid = isValid()
            checks.append(valid)
            return valid
        }
    }
}

extension OrderHelpEntryTests {
    func testNotificationWaitingForStatusCannotPromptAfterAnotherPageClosesThisAttempt() async throws {
        try await checkPromptAfterClosing(lead: true)
    }

    func testNotificationWaitingForStatusStillPromptsAfterAnotherPageClosesOtherPlatform() async throws {
        try await checkPromptAfterClosing(lead: false)
    }

    private func checkPromptAfterClosing(lead: Bool) async throws {
        let suite = "local-track-close-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hub = OrderSessionHub(defaults: defaults, notification: PendingTrackRaw.notDetermined)
        let ports = TrackNotificationPorts(hub: hub, rows: [
            track("taobao", offersHelp: false), track("jd", offersHelp: true),
        ])
        let probe = TrackCloseBeforePrompt(ports)
        let service = PendingTrackService(api: ports, hub: hub, env: probe)
        service.enterDisplay()
        defer {
            service.leaveDisplay()
            service.leave()
            ports.finishWaiting()
        }
        service.refresh()
        await waitUntil("两平台样例没有就绪") { service.inFlight == 0 && service.state.cards.count == 2 }
        let cards = service.state.cards
        XCTAssertEqual(cards.map(\.platform), ["taobao", "jd"])
        let first = try XCTUnwrap(cards.first)
        let other = try XCTUnwrap(cards.last)
        XCTAssertNotEqual(first.key, other.key)
        XCTAssertTrue(first.notificationRow)
        let ticket = service.ticket(for: first)
        ports.shouldWait = true
        service.requestNotification(ticket)
        await waitUntil("权限替身应先通过首次核对") { ports.waiting != nil }
        XCTAssertEqual(probe.checks, [true])
        XCTAssertTrue(hub.pushRowUsed)
        XCTAssertTrue(hub.closed.isEmpty)
        XCTAssertEqual(ports.prompts, 0)
        let closing = lead ? first.key : other.key
        probe.closing = closing
        ports.finishWaiting()
        await waitUntil("权限替身尚未结束") { ports.completed == 1 }
        XCTAssertEqual(probe.checks, [true, !lead])
        XCTAssertEqual(hub.closed, [closing])
        XCTAssertEqual(ports.requests, 1)
        XCTAssertEqual(ports.prompts, lead ? 0 : 1)
        XCTAssertEqual(hub.notification, lead ? PendingTrackRaw.notDetermined : PendingTrackRaw.granted)
        let survivor = lead ? other.key : first.key
        await waitUntil("关闭结果未同步") { service.state.cards.map(\.key) == [survivor] }
        XCTAssertEqual(ports.calls.map(\.operationId), ["listPendingTracks"])
    }
}

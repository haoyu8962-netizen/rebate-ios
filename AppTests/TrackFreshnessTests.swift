import CouliNetwork
import Foundation
@testable import OrderCore
import XCTest

/// 另一页的关闭已写进同一会话，原页的重绘仍在主线程排队。先执行原按钮，再等待重绘。
@MainActor
final class TrackFreshnessTests: XCTestCase {
    func testClosedLeadCannotUseNotificationWhenSecondIdentityReadIsUnknown() async throws {
        let scene = try TrackFreshnessScene()
        defer { scene.finish() }
        let (lead, other) = try await scene.ready()

        scene.hub.markClosed(lead.card.key)
        scene.notifyWithSecondReadUnavailable(lead)
        XCTAssertFalse(scene.hub.pushRowUsed)
        XCTAssertFalse(scene.persisted)
        await scene.settle()

        scene.assertUnused()
        XCTAssertEqual(scene.hub.closed, [lead.card.key])
        XCTAssertEqual(scene.service.state.cards.map(\.key), [other.card.key])
        XCTAssertEqual(scene.ports.calls.map(\.operationId), ["listPendingTracks"])
        let survivor = try XCTUnwrap(scene.service.state.cards.first)
        let fresh = scene.service.ticket(for: survivor)
        XCTAssertTrue(fresh.showsNotification)
        scene.service.requestNotification(fresh)
        await scene.settle()
        scene.assertGrantedOnce()
    }

    func testClosedAttemptRejectsOldDismissBeforeCardsRepublish() async throws {
        let scene = try TrackFreshnessScene()
        defer { scene.finish() }
        let (lead, other) = try await scene.ready()

        scene.hub.markClosed(lead.card.key)
        XCTAssertFalse(scene.service.dismiss(lead))
        XCTAssertTrue(scene.hub.dismissing.isEmpty)
        XCTAssertEqual(scene.service.inFlight, 0)
        await scene.settle()

        XCTAssertEqual(scene.ports.calls.map(\.operationId), ["listPendingTracks"])
        XCTAssertEqual(scene.hub.closed, [lead.card.key])
        XCTAssertEqual(scene.service.state.cards.map(\.key), [other.card.key])
        XCTAssertNil(scene.service.state.toast)
        scene.assertUnused()
    }

    func testClosingAnotherPlatformStillAllowsLeadNotificationOnce() async throws {
        let scene = try TrackFreshnessScene()
        defer { scene.finish() }
        let (lead, other) = try await scene.ready()

        scene.hub.markClosed(other.card.key)
        scene.service.requestNotification(lead)
        scene.service.requestNotification(lead)
        await scene.settle()

        scene.assertGrantedOnce()
        XCTAssertEqual(scene.hub.closed, [other.card.key])
        XCTAssertEqual(scene.service.state.cards.map(\.key), [lead.card.key])
        XCTAssertEqual(scene.ports.calls.map(\.operationId), ["listPendingTracks"])
    }

    func testClosingLeadPreservesOtherCardsDismissForItsOwnAttempt() async throws {
        let scene = try TrackFreshnessScene()
        defer { scene.finish() }
        let (lead, other) = try await scene.ready()

        scene.hub.markClosed(lead.card.key)
        XCTAssertTrue(scene.service.dismiss(other))
        XCTAssertFalse(scene.service.dismiss(other))
        await scene.settle()

        XCTAssertEqual(scene.ports.calls.map(\.operationId), ["listPendingTracks", "dismissPendingTrack"])
        let call = try XCTUnwrap(scene.ports.calls.last)
        XCTAssertEqual(call.pathParams, ["link_id": other.card.linkId])
        let body = try XCTUnwrap(call.body)
        let payload = try JSONSerialization.jsonObject(with: Data(body.utf8))
        XCTAssertEqual(payload as? [String: String], ["attempt_id": other.card.attemptId])
        XCTAssertEqual(scene.hub.closed, [lead.card.key, other.card.key])
        XCTAssertTrue(scene.hub.dismissing.isEmpty)
        XCTAssertTrue(scene.service.state.cards.isEmpty)
        scene.assertUnused()
    }
}

@MainActor
private final class TrackFreshnessScene: PendingTrackEnv {
    private let suite: String
    private let defaults: UserDefaults
    let hub: OrderSessionHub
    let ports: TrackNotificationPorts
    lazy var service = PendingTrackService(api: ports, hub: hub, env: self)
    private var readsDuringTap: Int?

    init() throws {
        let name = "local-track-freshness-" + UUID().uuidString
        suite = name
        defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        hub = OrderSessionHub(defaults: defaults, notification: PendingTrackRaw.notDetermined)
        let rows = ["taobao", "jd"].map { platform -> [String: Any] in
            [
                "link_id": "lnk-" + platform, "attempt_id": "att-" + platform + "-01", "platform": platform,
                "jumped_at": "2026-10-12T09:00:00+08:00", "show_claim_entry": false, "dismissed": false,
            ]
        }
        ports = TrackNotificationPorts(hub: hub, rows: rows)
    }

    func ready() async throws -> (PendingTrackTicket, PendingTrackTicket) {
        service.enterDisplay()
        service.refresh()
        await service.whenIdle()
        let cards = service.state.cards
        XCTAssertEqual(cards.map(\.platform), ["taobao", "jd"])
        let lead = service.ticket(for: try XCTUnwrap(cards.first))
        let other = service.ticket(for: try XCTUnwrap(cards.last))
        XCTAssertTrue(lead.showsNotification)
        XCTAssertFalse(other.showsNotification)
        XCTAssertNotEqual(lead.card.key, other.card.key)
        XCTAssertTrue(hub.closed.isEmpty)
        XCTAssertTrue(hub.dismissing.isEmpty)
        assertUnused()
        return (lead, other)
    }

    /// 只在旧点击同步执行期间注入一次短暂故障。提前拒绝旧票据或只取一次身份也应通过。
    func notifyWithSecondReadUnavailable(_ ticket: PendingTrackTicket) {
        readsDuringTap = 0
        defer { readsDuringTap = nil }
        service.requestNotification(ticket)
    }

    var requestedBefore: Bool {
        ports.requestedBefore
    }

    func currentOwner() -> OrderOwner {
        ports.currentOwner()
    }

    func isCurrent(_ owner: OrderOwner) -> Bool {
        check(owner) == .current
    }

    func check(_ owner: OrderOwner) -> IdentityCheck {
        guard ports.isCurrent(owner) else { return .stale }
        if let count = readsDuringTap {
            readsDuringTap = count + 1
            if count == 1 {
                return .unknown
            }
        }
        return .current
    }

    func requestPush(isValid: @escaping @MainActor () -> Bool) async {
        await ports.requestPush(isValid: isValid)
    }

    func settle() async {
        await service.pushTask?.value
        await service.whenIdle()
    }

    var persisted: Bool {
        defaults.bool(forKey: OrderSessionHub.pushRowUsedKey)
    }

    func assertUnused(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(hub.pushRowUsed, file: file, line: line)
        XCTAssertFalse(persisted, file: file, line: line)
        XCTAssertEqual(hub.notification, PendingTrackRaw.notDetermined, file: file, line: line)
        XCTAssertEqual(ports.requests, 0, file: file, line: line)
        XCTAssertEqual(ports.prompts, 0, file: file, line: line)
    }

    func assertGrantedOnce(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(hub.pushRowUsed, file: file, line: line)
        XCTAssertTrue(persisted, file: file, line: line)
        XCTAssertEqual(hub.notification, PendingTrackRaw.granted, file: file, line: line)
        XCTAssertEqual(ports.requests, 1, file: file, line: line)
        XCTAssertEqual(ports.prompts, 1, file: file, line: line)
        XCTAssertEqual(ports.completed, 1, file: file, line: line)
    }

    func finish() {
        service.leaveDisplay()
        service.leave()
        defaults.removePersistentDomain(forName: suite)
    }
}

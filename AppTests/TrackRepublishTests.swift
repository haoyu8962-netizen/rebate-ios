import Combine
@testable import Couli
import CouliNetwork
import Foundation
import OrderCore
import XCTest

/// 隔离 AppOrders.confirmPendingSlots 最终调用的服务。用内存身份和通知状态，避免 AppOrders 初始化时读系统设置。
@MainActor
private final class TrackRepublishScene: PendingTrackEnv {
    let ports: TrackNotificationPorts
    private let suite: String
    private let defaults: UserDefaults
    var readable = true
    lazy var service = PendingTrackService(api: ports, hub: ports.hub, env: self)

    init(rows: [[String: Any]]) throws {
        let name = "local-pending-republish-" + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: name))
        suite = name
        defaults = store
        let hub = OrderSessionHub(defaults: store, notification: PendingTrackRaw.notDetermined)
        ports = TrackNotificationPorts(hub: hub, rows: rows)
    }

    var requestedBefore: Bool {
        ports.requestedBefore
    }

    func currentOwner() -> OrderOwner {
        ports.currentOwner()
    }

    func check(_ owner: OrderOwner) -> IdentityCheck {
        guard readable else { return .unknown }
        return ports.isCurrent(owner) ? .current : .stale
    }

    func isCurrent(_ owner: OrderOwner) -> Bool {
        check(owner) == .current
    }

    func requestPush(isValid: @escaping @MainActor () -> Bool) async {
        await ports.requestPush(isValid: isValid)
    }

    func close() {
        service.leave()
        defaults.removePersistentDomain(forName: suite)
    }
}

extension OrderHelpEntryTests {
    func testTrackReconfirmingAnUnchangedOwnerDoesNotSynchronouslyPublishDuringRouteLookup() async throws {
        let scene = try TrackRepublishScene(rows: [track("taobao", offersHelp: true)])
        defer { scene.close() }
        let service = scene.service
        service.enterDisplay()
        await service.whenIdle()
        assertQuietConfirmation(scene)
        XCTAssertTrue(scene.ports.calls.isEmpty)

        service.refresh()
        await service.whenIdle()
        let card = try XCTUnwrap(service.state.cards.first)
        let ticket = service.ticket(for: card)
        XCTAssertTrue(ticket.showsNotification)
        assertQuietConfirmation(scene)
        XCTAssertEqual(service.ticket(for: card), ticket)
        XCTAssertEqual(scene.ports.calls.map(\.operationId), ["listPendingTracks"])
    }

    /// 只量已确认身份、没有挂起读取的同步调用栈。不能用 removeDuplicates 掩盖 objectWillChange。
    private func assertQuietConfirmation(_ scene: TrackRepublishScene) {
        let service = scene.service
        let owner = scene.currentOwner()
        let original = service.state
        XCTAssertTrue(owner.identityKnown)
        XCTAssertEqual(service.owner, owner)
        XCTAssertEqual(scene.check(owner), .current)
        XCTAssertEqual(service.inFlight, 0)
        var changes = 0
        var states: [PendingTrackState] = []
        let redraw = service.objectWillChange.sink { changes += 1 }
        let values = service.$state.dropFirst().sink { states.append($0) }
        defer {
            values.cancel()
            redraw.cancel()
        }
        service.identityConfirmed(owner)
        service.identityConfirmed(owner)
        XCTAssertEqual(changes, 0, "同一订单重挂或创建详情时，不能同步通知旧列表重画")
        XCTAssertTrue(states.isEmpty, "相同身份、相同状态被重复写入 \(states)")
        XCTAssertEqual(service.state, original)
        XCTAssertEqual(service.inFlight, 0)
    }

    func testTrackConfirmationRecomputesChangedPermissionAndResumesPendingReadOnce() async throws {
        let scene = try TrackRepublishScene(rows: [track("taobao", offersHelp: true)])
        defer { scene.close() }
        let service = scene.service
        service.enterDisplay()
        service.refresh()
        await service.whenIdle()
        let old = try XCTUnwrap(service.state.cards.first)
        XCTAssertTrue(old.notificationRow)
        var published: [PendingTrackState] = []
        let watch = service.$state.dropFirst().sink { published.append($0) }
        defer { watch.cancel() }

        // 权限已变，身份暂不可读时只保留旧卡；恢复身份必须更新通知行，即使此时没有登记读取。
        scene.readable = false
        scene.ports.hub.notification = PendingTrackRaw.denied
        await service.whenIdle()
        XCTAssertEqual(service.state.cards, [old])
        published.removeAll()
        scene.readable = true
        service.identityConfirmed(scene.currentOwner())
        await service.whenIdle()
        let updated = try XCTUnwrap(service.state.cards.first)
        XCTAssertEqual(updated.key, old.key)
        XCTAssertFalse(updated.notificationRow)
        XCTAssertEqual(published.last?.cards, [updated])
        XCTAssertEqual(scene.ports.calls.count, 1)

        // 身份再次暂不可读，本次有待补取。两次确认只能补读一次，结果必须发布给订阅者。
        published.removeAll()
        scene.readable = false
        scene.ports.rows = [track("jd", offersHelp: false)]
        service.refresh()
        await service.whenIdle()
        XCTAssertEqual(scene.ports.calls.count, 1)
        XCTAssertEqual(service.state.cards, [updated])
        scene.readable = true
        service.identityConfirmed(scene.currentOwner())
        service.identityConfirmed(scene.currentOwner())
        await service.whenIdle()
        XCTAssertEqual(scene.ports.calls.map(\.operationId), ["listPendingTracks", "listPendingTracks"])
        XCTAssertEqual(service.state.cards.map(\.platform), ["jd"])
        XCTAssertEqual(published.last?.cards, service.state.cards)
        XCTAssertEqual(scene.ports.requests, 0)
    }

    func testTrackOverlappingRemountInvalidatesOldActionsAndNotifiesSurvivingView() async throws {
        let scene = try TrackRepublishScene(rows: [track("taobao", offersHelp: true)])
        defer { scene.close() }
        let service = scene.service
        service.enterDisplay()
        service.refresh()
        await service.whenIdle()
        let card = try XCTUnwrap(service.state.cards.first)
        let old = service.ticket(for: card)
        service.leaveDisplay()
        XCTAssertFalse(service.dismiss(old))
        service.enterDisplay()
        let remounted = service.ticket(for: card)
        XCTAssertNotEqual(remounted, old)
        // 新视图先出现，旧视图后消失。即使卡的内容完全相同，留下的一份仍需收到刷新信号以换票。
        service.enterDisplay()
        let before = service.state
        var changes = 0
        let redraw = service.objectWillChange.sink { changes += 1 }
        service.leaveDisplay()
        await service.whenIdle()
        redraw.cancel()
        XCTAssertTrue(service.displayed)
        XCTAssertEqual(service.state, before)
        XCTAssertGreaterThan(changes, 0, "不能在所有发布入口按卡片内容全局去重")
        let live = service.ticket(for: card)
        XCTAssertNotEqual(live, remounted)
        XCTAssertTrue(live.showsNotification)
        for retired in [old, remounted] {
            XCTAssertFalse(service.dismiss(retired))
            service.requestNotification(retired)
        }
        XCTAssertFalse(scene.ports.hub.pushRowUsed)
        XCTAssertEqual(scene.ports.calls.count, 1)
        XCTAssertTrue(service.dismiss(live))
        await service.whenIdle()
        XCTAssertEqual(scene.ports.calls.map(\.operationId), ["listPendingTracks", "dismissPendingTrack"])
        XCTAssertTrue(service.state.cards.isEmpty)
        XCTAssertEqual(scene.ports.requests, 0)
    }
}

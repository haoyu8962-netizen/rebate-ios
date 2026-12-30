import Foundation
import XCTest
@testable import Router

/// BR-ID-10。首次操作时间与最后完成前置步骤的时间分开记录，只有后者决定有效期。
final class PendingActionTimelineTests: XCTestCase {
    private let start: Int64 = 1_800_000_000_000

    private func record(_ backend: PendingActionBackend) throws -> [String: Any] {
        let data = Data(try XCTUnwrap(backend.read()).utf8)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testStepsResetTimerAndKeepCreationAcrossRestarts() throws {
        let name = "PendingActionTimelineTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let backend = UserDefaultsPendingBackend(defaults: defaults)
        let store = PendingActionStore(backend: backend)
        XCTAssertTrue(store.save(action: "open_route", values: ["route": .string("OrderList")],
                                 now: start, origin: "in_app"))
        let first = try record(backend)
        XCTAssertEqual(first["created_at"] as? Int64, start)
        XCTAssertEqual(first["timer_started_at"] as? Int64, start)
        store.markStepDone(now: start + 550_000)
        let restored = PendingActionStore(backend: UserDefaultsPendingBackend(defaults: defaults))
        let snapshot = try XCTUnwrap(restored.load(now: start + 1_150_000))
        XCTAssertEqual(snapshot.createdAt, start)
        XCTAssertEqual(snapshot.timerStartedAt, start + 550_000)
        XCTAssertEqual(snapshot.origin, "in_app")
        XCTAssertEqual(snapshot.paramValues, ["route": .string("OrderList")])
        restored.markStepDone(now: start + 1_150_000)
        let last = try record(backend)
        XCTAssertEqual(last["created_at"] as? Int64, start)
        XCTAssertEqual(last["timer_started_at"] as? Int64, start + 1_150_000)
        XCTAssertNotNil(restored.load(now: start + 1_750_000))
        XCTAssertNil(restored.load(now: start + 1_750_001))
        XCTAssertNil(backend.read())
    }

    func testExistingVersionOneKeepsItsLastKnownTimeOnNextWrite() throws {
        let backend = MemoryPendingBackend()
        let old = """
        {"v":1,"action":"open_route","params":{"route":"Home"},"timer_started_at":100,"origin":"agent_card"}
        """
        backend.write(old)
        let store = PendingActionStore(backend: backend)
        let pending = try XCTUnwrap(store.load(now: 200))
        XCTAssertEqual(pending.origin, "agent_card")
        XCTAssertEqual(pending.createdAt, 100)
        XCTAssertEqual(backend.read(), old, "单纯读取不重写，不刷新计时")
        store.markStepDone(now: 300)
        let migrated = try record(backend)
        XCTAssertEqual(migrated["v"] as? Int, 1)
        XCTAssertEqual(migrated["created_at"] as? Int64, 100)
        XCTAssertEqual(migrated["timer_started_at"] as? Int64, 300)
        XCTAssertEqual(migrated["origin"] as? String, "agent_card")
        XCTAssertEqual(migrated["params"] as? [String: String], ["route": "Home"])
    }

    func testReplacementGetsIndependentTimeEvenForSameAction() throws {
        let backend = MemoryPendingBackend()
        let store = PendingActionStore(backend: backend)
        for time in [start, start + 5000] {
            XCTAssertTrue(store.save(action: "open_route", params: ["route": "OrderList"], now: time))
            store.markStepDone(now: time + 2000)
            let current = try record(backend)
            XCTAssertEqual(current["created_at"] as? Int64, time)
            XCTAssertEqual(current["timer_started_at"] as? Int64, time + 2000)
        }
        XCTAssertFalse(store.save(action: "other", params: ["token": "synthetic"], now: start + 8000))
        XCTAssertEqual(try record(backend)["created_at"] as? Int64, start + 5000)
    }

    @MainActor
    func testOnlyReplacingTheActionChangesItsRegistrationTime() throws {
        let backend = MemoryPendingBackend()
        let store = PendingActionStore(backend: backend)
        XCTAssertTrue(store.save(action: "open_route", params: ["route": "Home"], now: start))
        let first = try XCTUnwrap(store.load(now: start))
        store.markStepDone(now: start + 10)
        let renewed = try XCTUnwrap(store.load(now: start + 10))
        XCTAssertTrue(Router.sameRecord(first, renewed))
        XCTAssertTrue(store.save(action: "open_route", params: ["route": "Home"], now: start + 10))
        let next = try XCTUnwrap(store.load(now: start + 10))
        XCTAssertFalse(Router.sameRecord(renewed, next))
    }

    func testExpiredRecordCannotBeRenewedOrRestoredAfter601Seconds() {
        let backend = MemoryPendingBackend()
        let store = PendingActionStore(backend: backend)
        XCTAssertTrue(store.save(action: "open_link", params: ["kind": "login"], now: start))
        store.markStepDone(now: start + 601_000)
        XCTAssertNil(backend.read())
        XCTAssertNil(PendingActionStore(backend: backend).load(now: start + 601_000))
    }
}

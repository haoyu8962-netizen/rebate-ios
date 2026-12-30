@testable import Clipboard
import Foundation
import XCTest

enum SharedClipboard {
    typealias Row = [String: Any]

    static func load(_ name: String = "clipboard") throws -> Row {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 {
            url.deleteLastPathComponent()
        }
        url.appendPathComponent("contracts/snapshot/specs/client/\(name)-vectors.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Row)
    }
}

/// DSX-42a。用真实设备开关、场景入口及同一轮次的恢复入口，不预置剪贴板权限，也不碰系统剪贴板。
@MainActor
final class ImportGateTests: XCTestCase {
    typealias Row = SharedClipboard.Row

    func testAllIOSImportGates() throws {
        let gate = try XCTUnwrap(try SharedClipboard.load()["importGate"] as? Row)
        let cases = try XCTUnwrap(gate["cases"] as? [Row])
        var count = 0
        for row in cases where try XCTUnwrap(row["platforms"] as? [String]).contains("ios") {
            try exercise(row)
            count += 1
        }
        XCTAssertEqual(count, 73)
    }

    private func preference(_ state: Row) throws -> ClipboardAutoSwitch {
        let store = MemoryClipboardHashStore()
        let settings = ClipboardAutoSwitch(store: store)
        if let value = state["enabled"] as? Bool {
            XCTAssertTrue(settings.set(value))
            XCTAssertEqual(store.read(ClipboardAutoSwitch.key), value ? "on" : "off")
        } else {
            XCTAssertTrue(state["enabled"] is NSNull)
            XCTAssertNil(store.read(ClipboardAutoSwitch.key))
        }
        let fresh = ClipboardAutoSwitch(store: store)
        XCTAssertEqual(fresh.isOn, (state["enabled"] as? Bool) != false)
        return fresh
    }

    private func environment(_ state: Row) throws -> ImportEnvironment {
        var env = try ImportEnvironment(
            privacyAgreed: XCTUnwrap(state["privacyAgreed"] as? Bool),
            route: XCTUnwrap(state["route"] as? String),
            homeRoot: XCTUnwrap(state["homeRoot"] as? Bool),
            modal: XCTUnwrap(state["modal"] as? String),
            config: XCTUnwrap(state["config"] as? Row)
        )
        env.pageReady = try XCTUnwrap(state["pageReady"] as? Bool)
        env.interactive = try XCTUnwrap(state["interactive"] as? Bool)
        env.focused = try XCTUnwrap(state["focused"] as? Bool)
        env.webSuppressed = try XCTUnwrap(state["webSuppressed"] as? Bool)
        return env
    }

    private func exercise(_ row: Row) throws {
        let name = try XCTUnwrap(row["name"] as? String)
        let state = try XCTUnwrap(row["state"] as? Row)
        let gate = try Gate(settings: preference(state), env: environment(state))
        let coordinator = gate.coordinator
        if try XCTUnwrap(state["foreground"] as? Bool) {
            coordinator.willEnterForeground()
        }
        if try XCTUnwrap(state["consumed"] as? Bool) {
            coordinator.consume(coordinator.round)
        }
        coordinator.pageReady()
        gate.check(try XCTUnwrap(row["expect"] as? Row), name)
        if let recovery = row["afterReady"] as? Row {
            gate.env.route = try XCTUnwrap(recovery["route"] as? String)
            gate.env.homeRoot = try XCTUnwrap(recovery["homeRoot"] as? Bool)
            gate.env.pageReady = true
            gate.env.interactive = true
            gate.env.focused = true
            gate.env.modal = "none"
            coordinator.pageReady()
            gate.check(recovery, name + " 目标就绪")
        }
        let reads = gate.reads
        coordinator.pageReady()
        XCTAssertEqual(gate.reads, reads, name)
    }

    @MainActor
    private final class Gate {
        let settings: ClipboardAutoSwitch
        var env: ImportEnvironment
        var reads = 0
        lazy var coordinator = ImportCoordinator { [weak self] _, round in
            self?.attempt(round)
        }

        init(settings: ClipboardAutoSwitch, env: ImportEnvironment) {
            self.settings = settings
            self.env = env
        }

        private func attempt(_ round: Int64) {
            if coordinator.claim(round, environment: env, preference: settings) {
                reads += 1
                XCTAssertFalse(coordinator.claim(round, environment: env, preference: settings))
            }
        }

        func check(_ expected: Row, _ name: String) {
            XCTAssertEqual(reads, expected["reads"] as? Int, name)
            // 旧用途说明入口已移除，向量如恢复它则失败。
            XCTAssertEqual(expected["notices"] as? Int, 0, name)
            if let pending = expected["pending"] as? Bool {
                XCTAssertEqual(coordinator.pending, pending, name)
            }
            if let consumed = expected["consumed"] as? Bool {
                XCTAssertEqual(coordinator.readThisForeground, consumed, name)
            }
        }
    }

    func testOldRoundCannotClaimOnWakeAndReactivationCannotReopen() {
        let settings = ClipboardAutoSwitch(store: MemoryClipboardHashStore())
        var env = ImportEnvironment(privacyAgreed: true, route: "Home", homeRoot: true, modal: "none", config: [:])
        env.pageReady = true
        env.interactive = true
        let gate = Gate(settings: settings, env: env)
        let coordinator = gate.coordinator
        coordinator.onActive()
        let first = coordinator.round
        XCTAssertTrue(coordinator.pending)
        coordinator.onBackground()
        gate.env.focused = true
        coordinator.willEnterForeground()
        XCTAssertFalse(coordinator.claim(first, environment: gate.env, preference: settings))
        XCTAssertTrue(coordinator.pending)
        coordinator.onActive()
        coordinator.onActive()
        XCTAssertEqual(gate.reads, 1)
        coordinator.onBackground()
        gate.env.throttled = true
        coordinator.onActive()
        gate.env.throttled = false
        coordinator.pageReady()
        XCTAssertEqual(gate.reads, 1)
    }
}

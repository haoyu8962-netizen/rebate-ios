#if DEBUG
import Config
@testable import Couli
import Foundation
import Router
import Trade
import XCTest

@MainActor
final class DebugClientClockTests: XCTestCase {
    private let flag = "-CLIENT_CLOCK_OFFSET_SEC"
    private let base: Int64 = 1_800_000_000_000

    private func environment(_ selected: AppEnvironment) throws -> EnvironmentStore {
        let suite = "DebugClientClockTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return EnvironmentStore(defaultEnvironment: selected, defaults: defaults, registry: .init())
    }

    private func clock(_ environment: EnvironmentStore, seconds: Int) -> () -> Int64 {
        DebugClientClock.make(environment: environment, arguments: [flag, String(seconds)], now: { [base] in base })
    }

    func testOnlyDesignatedNonproductionEnvironmentsCanAdjust() throws {
        let other = AppEnvironment(id: "unknown", endpoints: AppEnvironment.test.endpoints)
        for selected in [AppEnvironment.local, .test, .staging, .prod, other] {
            let env = try environment(selected)
            let seconds: Int64 = (selected == .prod || selected == other) ? 0 : 601
            XCTAssertEqual(clock(env, seconds: 601)(), base + seconds * 1000, selected.id)
            XCTAssertEqual(clock(env, seconds: -601)(), base - seconds * 1000, selected.id)
        }
    }

    func testSwitchToProductionRestoresWallTimeForExistingReader() throws {
        let env = try environment(.test)
        let reader = clock(env, seconds: 600)
        XCTAssertEqual(reader(), base + 600_000)
        try env.switchTo(.prod)
        XCTAssertEqual(reader(), base)
        try env.switchTo(.staging)
        XCTAssertEqual(reader(), base + 600_000)
    }

    func testNoOverrideForMissingAmbiguousOrInvalidSettings() throws {
        let env = try environment(.test)
        for args in [[], [flag], [flag, "bad"], [flag, "2.5"], [flag, "1", flag, "2"],
                     [flag, String(Int64.max)], [flag, String(Int64.max / 1000)], [flag, "-90000000000"]] {
            let current = DebugClientClock.make(environment: env, arguments: args, now: { [base] in base })
            XCTAssertEqual(current(), base)
        }
    }

    func testColdStartThresholdUsesPendingClockOnly() throws {
        let env = try environment(.test)
        for seconds in [600, 601] {
            let backend = MemoryPendingBackend()
            let first = PendingActionStore(backend: backend, clock: clock(env, seconds: 0))
            XCTAssertTrue(first.save(action: "open_route", params: ["route": "OrderList"], now: first.now))
            let next = PendingActionStore(backend: backend, clock: clock(env, seconds: seconds))
            XCTAssertEqual(next.load(now: next.now) != nil, seconds == 600)
            XCTAssertEqual(backend.read() != nil, seconds == 600)
        }
    }

    func testBackgroundDurationAt1799And1800Seconds() throws {
        let env = try environment(.staging)
        for seconds in [1799, 1800] {
            var read = clock(env, seconds: 0)
            let counter = AuthSheetCounter { read() }
            XCTAssertTrue(counter.tryAutoPop("taobao"))
            XCTAssertTrue(counter.tryAutoPop("taobao"))
            XCTAssertFalse(counter.tryAutoPop("taobao"))
            counter.onBackground()
            read = clock(env, seconds: seconds)
            counter.onForeground()
            XCTAssertEqual(counter.tryAutoPop("taobao"), seconds == 1800)
        }
    }
}
#endif

import Foundation
@testable import LocalCheck
import UIKit
import XCTest

/// 应用的单调时钟可精确推进，系统专用板另设 60 秒真实过期保护，不让调度负载改变逻辑时序。
@MainActor
final class ManualPasteSessionClock: PasteSessionClock {
    typealias Instant = ContinuousClock.Instant

    @MainActor
    final class Alarm {
        let end: Instant
        let action: @MainActor () -> Void
        var cancelled = false
        var fired = false

        init(end: Instant, action: @escaping @MainActor () -> Void) {
            self.end = end
            self.action = action
        }

        /// 模拟计时器到期、回调已经入队，随后才收到取消。
        func deliverLate() {
            XCTAssertTrue(cancelled)
            XCTAssertFalse(fired)
            fired = true
            action()
        }
    }

    private(set) var now = Instant.now
    private(set) var lifetimes: [Duration] = []
    private var alarms: [Alarm] = []

    var next: Alarm? {
        alarms.filter { !$0.cancelled && !$0.fired }.min { $0.end < $1.end }
    }

    func expirationDate(for lifetime: Duration) -> Date {
        lifetimes.append(lifetime)
        return Date().addingTimeInterval(60)
    }

    func schedule(until end: Instant, _ action: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let alarm = Alarm(end: end, action: action)
        alarms.append(alarm)
        return { alarm.cancelled = true }
    }

    func advance(by duration: Duration, deliver: Bool = true) {
        let target = now + duration
        if deliver {
            while let alarm = next, alarm.end <= target {
                now = max(now, alarm.end)
                alarm.fired = true
                alarm.action()
            }
        }
        now = target
    }
}

@MainActor
final class PasteSessionClockTests: XCTestCase {
    private func checkHeld(_ board: UIPasteboard, in session: PasteBoardSession) {
        XCTAssertTrue(session.active)
        XCTAssertTrue(session.isCurrent(board))
        XCTAssertEqual(UIPasteboard(name: board.name, create: false)?.numberOfItems, 25)
    }

    private func checkRemoved(_ name: UIPasteboard.Name, from session: PasteBoardSession) {
        XCTAssertNil(UIPasteboard(name: name, create: false))
        XCTAssertFalse(session.active)
    }

    func testIdleExpiresAtTwentyMillisecondsAndNotAtNineteen() {
        let clock = ManualPasteSessionClock()
        let session = PasteBoardSession(
            reuse: true,
            idle: .milliseconds(20),
            lifetime: .milliseconds(100),
            clock: clock
        )
        defer { session.stop() }
        let board = session.acquire()
        let name = board.name
        clock.advance(by: .milliseconds(13))
        session.release(board, cancelled: false)
        XCTAssertEqual(clock.next?.end, clock.now + .milliseconds(20))
        clock.advance(by: .milliseconds(19))
        checkHeld(board, in: session)
        clock.advance(by: .milliseconds(1))
        checkRemoved(name, from: session)
        XCTAssertNil(clock.next)
    }

    func testAbsoluteLimitIsEightyMillisecondsEvenAfterReuseAtFifty() {
        let clock = ManualPasteSessionClock()
        let session = PasteBoardSession(
            reuse: true,
            idle: .milliseconds(100),
            lifetime: .milliseconds(80),
            clock: clock
        )
        defer { session.stop() }
        let deadline = clock.now + .milliseconds(80)
        let first = session.acquire()
        let name = first.name
        session.release(first, cancelled: false)
        clock.advance(by: .milliseconds(50))
        let second = session.acquire()
        XCTAssertEqual(second.name, name)
        session.release(second, cancelled: false)
        XCTAssertEqual(clock.next?.end, deadline)
        XCTAssertEqual(clock.lifetimes, [.milliseconds(80)])
        clock.advance(by: .milliseconds(29))
        checkHeld(second, in: session)
        clock.advance(by: .milliseconds(1))
        checkRemoved(name, from: session)
    }

    func testCancelledIdleAlarmDeliveredDuringReuseCannotEvictCurrentBoard() throws {
        let clock = ManualPasteSessionClock()
        let session = PasteBoardSession(
            reuse: true,
            idle: .milliseconds(20),
            lifetime: .milliseconds(100),
            clock: clock
        )
        defer { session.stop() }
        let board = session.acquire()
        let name = board.name
        session.release(board, cancelled: false)
        let idle = try XCTUnwrap(clock.next)
        clock.advance(by: .milliseconds(19))
        let current = session.acquire()
        XCTAssertEqual(current.name, name)
        clock.advance(by: .milliseconds(1))
        idle.deliverLate()
        checkHeld(current, in: session)
        clock.advance(by: .milliseconds(79))
        checkHeld(current, in: session)
        clock.advance(by: .milliseconds(1))
        checkRemoved(name, from: session)
        session.release(current, cancelled: false)
        checkRemoved(name, from: session)
    }

    func testExpiredInputsCannotBeReusedWhenDueCallbackIsStillQueued() throws {
        for duration in [Duration.milliseconds(20), .milliseconds(100)] {
            let clock = ManualPasteSessionClock()
            let session = PasteBoardSession(reuse: true, idle: duration, lifetime: .milliseconds(80), clock: clock)
            defer { session.stop() }
            let first = session.acquire()
            let name = first.name
            session.release(first, cancelled: false)
            let old = try XCTUnwrap(clock.next)
            let wait = min(duration, .milliseconds(80))
            XCTAssertEqual(old.end, clock.now + wait)
            clock.advance(by: wait, deliver: false)
            XCTAssertFalse(session.isCurrent(first))
            let replacement = session.acquire()
            XCTAssertNotEqual(replacement.name, name)
            XCTAssertNil(UIPasteboard(name: name, create: false))
            old.deliverLate()
            checkHeld(replacement, in: session)
        }
    }

    func testLateReleaseAtHardDeadlineCannotStartAnotherIdlePeriod() throws {
        let clock = ManualPasteSessionClock()
        let session = PasteBoardSession(reuse: true, idle: .milliseconds(20), lifetime: .milliseconds(80), clock: clock)
        defer { session.stop() }
        let first = session.acquire()
        let name = first.name
        let old = try XCTUnwrap(clock.next)
        clock.advance(by: .milliseconds(80), deliver: false)
        session.release(first, cancelled: false)
        checkRemoved(name, from: session)
        XCTAssertNil(clock.next)
        let newer = session.acquire()
        old.deliverLate()
        checkHeld(newer, in: session)
    }

    func testFifteenSecondIdlePeriodNeverExtendsOriginalSixtySecondLimit() {
        let clock = ManualPasteSessionClock()
        let session = PasteBoardSession(reuse: true, idle: .seconds(15), lifetime: .seconds(60), clock: clock)
        defer { session.stop() }
        let limit = clock.now + .seconds(60)
        let first = session.acquire()
        let name = first.name
        let version = first.changeCount
        session.release(first, cancelled: false)
        for _ in 0..<4 {
            clock.advance(by: .seconds(14))
            let board = session.acquire()
            XCTAssertEqual(board.name, name)
            XCTAssertEqual(board.changeCount, version)
            session.release(board, cancelled: false)
            XCTAssertEqual(clock.next?.end, min(limit, clock.now + .seconds(15)))
        }
        XCTAssertEqual(clock.lifetimes, [.seconds(60)])
        clock.advance(by: .milliseconds(3999))
        checkHeld(first, in: session)
        clock.advance(by: .milliseconds(1))
        checkRemoved(name, from: session)
    }
}

/// 用生产计时器单独复核。先证明取得了截止前后的观测窗口，再判断板是否按时移除。
extension PasteSessionClockTests {
    private typealias Instant = ContinuousClock.Instant

    private struct MissedWindow: LocalizedError {
        let stage: String
        var errorDescription: String? {
            "未获得「\(stage)」的真实计时窗口，不能判定通过"
        }
    }

    private func requireWindow(before end: Instant, stage: String) throws {
        guard ContinuousClock.now < end else { throw MissedWindow(stage: stage) }
    }

    private func verifyRemoval(
        _ name: UIPasteboard.Name, from session: PasteBoardSession, earliest: Instant, before end: Instant
    ) async throws {
        while session.active, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(15))
        }
        guard !session.active else {
            XCTFail("真实计时窗口结束后专用板仍未移除")
            return
        }
        try requireWindow(before: end, stage: "截止后确认销毁")
        XCTAssertGreaterThanOrEqual(ContinuousClock.now, earliest, "专用板被提前移除")
        checkRemoved(name, from: session)
    }

    func testRealClockRemovesIdleBoardBeforeHardDeadline() async throws {
        let idle = Duration.milliseconds(600)
        let lifetime = Duration.seconds(4)
        let session = PasteBoardSession(reuse: true, idle: idle, lifetime: lifetime)
        defer { session.stop() }
        let start = ContinuousClock.now
        let board = session.acquire()
        let name = board.name
        let releasing = ContinuousClock.now
        session.release(board, cancelled: false)
        let released = ContinuousClock.now
        try await Task.sleep(for: .milliseconds(150))
        try requireWindow(before: releasing + idle, stage: "空闲截止前")
        checkHeld(board, in: session)
        let limit = min(start + lifetime, released + .milliseconds(1400))
        try await verifyRemoval(name, from: session, earliest: releasing + idle, before: limit)
    }

    func testRealClockReacquiringDoesNotExtendOriginalDeadline() async throws {
        let lifetime = Duration.seconds(2)
        let session = PasteBoardSession(reuse: true, idle: .seconds(4), lifetime: lifetime)
        defer { session.stop() }
        let start = ContinuousClock.now
        let first = session.acquire()
        let created = ContinuousClock.now
        let name = first.name
        session.release(first, cancelled: false)
        try await Task.sleep(for: .milliseconds(1000))
        try requireWindow(before: start + lifetime, stage: "首次截止前重领")
        let reacquiring = ContinuousClock.now
        let second = session.acquire()
        try requireWindow(before: start + lifetime, stage: "重领完成且首次时限未过")
        XCTAssertEqual(second.name, name)
        checkHeld(second, in: session)
        session.release(second, cancelled: false)
        try requireWindow(before: start + lifetime, stage: "首次截止前再次归还")
        // 如果误从第二次领用时重新计时，板至少会活到 reacquiring + lifetime。必须在此之前观察到销毁。
        let limit = min(created + lifetime + .milliseconds(650), reacquiring + lifetime)
        try await verifyRemoval(name, from: session, earliest: start + lifetime, before: limit)
    }

    func testRealClockOldIdleTimerCannotInterruptActiveDetector() async throws {
        let idle = Duration.milliseconds(600)
        let lifetime = Duration.seconds(4)
        let session = PasteBoardSession(reuse: true, idle: idle, lifetime: lifetime)
        defer { session.stop() }
        let start = ContinuousClock.now
        let first = session.acquire()
        let name = first.name
        let releasing = ContinuousClock.now
        session.release(first, cancelled: false)
        let released = ContinuousClock.now
        var calls = 0
        let records = await PasteSample.run(session: session) { board in
            calls += 1
            do {
                try self.requireWindow(before: releasing + idle, stage: "旧空闲计时结束前开始检测")
                XCTAssertEqual(board.name, name)
                try await Task.sleep(until: released + .milliseconds(950), clock: .continuous)
                try self.requireWindow(before: start + lifetime, stage: "旧空闲截止后且总时限内")
                XCTAssertGreaterThan(ContinuousClock.now, released + idle)
                self.checkHeld(board, in: session)
                let modes = ["probableWebURL": "false", "probableWebSearch": "true", "links": "false"]
                return Array(repeating: modes, count: 25)
            } catch {
                XCTFail(error.localizedDescription)
                return nil
            }
        }
        try requireWindow(before: start + lifetime, stage: "仍在总时限内收到完整结果")
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(records.count, 25)
        XCTAssertTrue(records.allSatisfy(\.passed))
        session.stop()
        checkRemoved(name, from: session)
    }
}

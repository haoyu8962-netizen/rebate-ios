import Foundation
@testable import LocalCheck
import UIKit
import XCTest

/// 只接触当前测试创建的临时专用板。只核对元数据和移除结果，不从板里取出文本。
@MainActor
final class PasteSessionTests: XCTestCase {
    private func makeSession(reuse: Bool = true) -> PasteBoardSession {
        PasteBoardSession(reuse: reuse, idle: .seconds(15), lifetime: .seconds(60))
    }

    private func acquire(_ session: PasteBoardSession) -> UIPasteboard {
        let board = session.acquire()
        XCTAssertTrue(session.active)
        XCTAssertEqual(board.numberOfItems, 25)
        XCTAssertNotNil(UIPasteboard(name: board.name, create: false))
        return board
    }

    private func assertRemoved(_ name: UIPasteboard.Name, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(UIPasteboard(name: name, create: false), "专用板仍在", file: file, line: line)
    }

    /// 条数不变，替换成倒序的本机合成样例。只比 numberOfItems 的实现不能通过。
    private func reorder(_ board: UIPasteboard) {
        let name = board.name
        let version = board.changeCount
        let items: [[String: Any]] = PasteSample.all.reversed().map { ["public.utf8-plain-text": $0.text] }
        XCTAssertEqual(items.count, 25)
        board.setItems(items, options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(5)])
        if let current = UIPasteboard(name: name, create: false) {
            XCTAssertEqual(current.numberOfItems, 25)
            XCTAssertNotEqual(current.changeCount, version)
        }
    }

    func testConsecutiveMeasurementsReuseUnchangedInputsUntilStopped() {
        let session = makeSession()
        defer { session.stop() }
        XCTAssertFalse(session.active)
        let first = acquire(session)
        let name = first.name
        let version = first.changeCount
        session.release(first, cancelled: false)
        XCTAssertTrue(session.active)
        let second = acquire(session)
        XCTAssertEqual(second.name, name)
        XCTAssertEqual(second.changeCount, version, "复用期间不能重写输入")
        session.release(second, cancelled: false)
        session.stop()
        XCTAssertFalse(session.active)
        assertRemoved(name)
        session.stop()
        XCTAssertFalse(session.active)
    }

    func testNonReusingSessionDestroysEachBoardAtRelease() {
        let session = makeSession(reuse: false)
        defer { session.stop() }
        var names = Set<UIPasteboard.Name>()
        for _ in 0..<2 {
            let board = acquire(session)
            let name = board.name
            XCTAssertTrue(names.insert(name).inserted)
            session.release(board, cancelled: false)
            XCTAssertFalse(session.active)
            assertRemoved(name)
        }
    }

    func testCancelledReleaseImmediatelyRemovesRetainedInputs() {
        let session = makeSession()
        defer { session.stop() }
        let first = acquire(session)
        let name = first.name
        session.release(first, cancelled: false)
        let current = acquire(session)
        XCTAssertEqual(current.name, name)
        session.release(current, cancelled: true)
        XCTAssertFalse(session.active)
        assertRemoved(name)
        XCTAssertNotEqual(acquire(session).name, name)
    }

    func testConcurrentAcquisitionAndLateCancellationDoNotInvalidateNewBoard() {
        let session = makeSession()
        defer { session.stop() }
        let first = acquire(session)
        let original = first.name
        let second = acquire(session)
        let newer = second.name
        let version = second.changeCount
        XCTAssertNotEqual(original, newer)
        session.release(first, cancelled: true)
        assertRemoved(original)
        XCTAssertTrue(session.active)
        XCTAssertEqual(UIPasteboard(name: newer, create: false)?.changeCount, version)
        session.release(second, cancelled: false)
        let third = acquire(session)
        XCTAssertEqual(third.name, newer)
        XCTAssertEqual(third.changeCount, version)
        session.stop()
        assertRemoved(newer)
    }

    func testStopWhileHeldThenLateReleaseCannotRestoreOldBoardOrRemoveItsSuccessor() {
        let session = makeSession()
        defer { session.stop() }
        let old = acquire(session)
        let name = old.name
        session.stop()
        XCTAssertFalse(session.active)
        assertRemoved(name)
        let current = acquire(session)
        let newer = current.name
        XCTAssertNotEqual(newer, name)
        session.release(old, cancelled: false)
        XCTAssertTrue(session.active)
        assertRemoved(name)
        XCTAssertEqual(UIPasteboard(name: newer, create: false)?.numberOfItems, 25)
        session.release(current, cancelled: false)
        XCTAssertEqual(acquire(session).name, newer)
    }

    func testSameCountMutationBeforeReleaseOrBetweenRunsForcesReplacement() {
        for whileHeld in [true, false] {
            let session = makeSession()
            defer { session.stop() }
            let first = acquire(session)
            let original = first.name
            if whileHeld {
                reorder(first)
                session.release(first, cancelled: false)
                XCTAssertFalse(session.active)
                assertRemoved(original)
            } else {
                session.release(first, cancelled: false)
                reorder(first)
            }
            let second = acquire(session)
            XCTAssertNotEqual(second.name, original)
            assertRemoved(original)
        }
    }

    func testIdleBoardIsActuallyRemovedWithoutAnotherAcquire() {
        let clock = ManualPasteSessionClock()
        let session = PasteBoardSession(
            reuse: true,
            idle: .milliseconds(20),
            lifetime: .milliseconds(100),
            clock: clock
        )
        defer { session.stop() }
        let board = acquire(session)
        let name = board.name
        session.release(board, cancelled: false)
        XCTAssertTrue(session.active)
        clock.advance(by: .milliseconds(60))
        assertRemoved(name)
        XCTAssertFalse(session.active)
    }

    func testIdleExpiryFromPreviousReleaseCannotRemoveBoardInUse() {
        let clock = ManualPasteSessionClock()
        let session = PasteBoardSession(
            reuse: true,
            idle: .milliseconds(20),
            lifetime: .milliseconds(100),
            clock: clock
        )
        defer { session.stop() }
        let first = acquire(session)
        let name = first.name
        session.release(first, cancelled: false)
        let second = acquire(session)
        XCTAssertEqual(second.name, name)
        clock.advance(by: .milliseconds(45))
        XCTAssertTrue(session.active)
        XCTAssertEqual(UIPasteboard(name: name, create: false)?.numberOfItems, 25)
        session.release(second, cancelled: true)
        assertRemoved(name)
    }

    func testReuseDoesNotExtendAbsoluteLifetime() {
        let clock = ManualPasteSessionClock()
        let session = PasteBoardSession(
            reuse: true,
            idle: .milliseconds(100),
            lifetime: .milliseconds(80),
            clock: clock
        )
        defer { session.stop() }
        let first = acquire(session)
        let name = first.name
        session.release(first, cancelled: false)
        clock.advance(by: .milliseconds(50))
        let second = acquire(session)
        XCTAssertEqual(second.name, name)
        session.release(second, cancelled: false)
        // 距初次创建至少 100ms，距最近归还约 50ms。即使还没闲置满 100ms 也要清理。
        clock.advance(by: .milliseconds(50))
        assertRemoved(name)
        XCTAssertFalse(session.active)
    }
}

extension PasteSessionTests {
    private typealias Observations = [[String: String]]

    private func observations(offset: Int) -> Observations {
        (0..<25).map { index in
            let value = index + offset
            return [
                "probableWebURL": String(value.isMultiple(of: 2)),
                "probableWebSearch": String(value % 3 == 1),
                "links": String(value % 5 < 2),
            ]
        }
    }

    private func assertRecords(_ records: [LabRecord], expected: Observations?) {
        let groups = ["tb_short", "tb_token", "jd", "pdd", "invite"]
        let samples = groups.flatMap { group in (1...5).map { PasteSample(group: group, number: $0) } }
        XCTAssertEqual(records.map(\.id), samples.map(\.id))
        for (index, pair) in zip(records, samples).enumerated() {
            let (record, sample) = pair
            var fields = expected?[index] ?? [:]
            fields["text"] = sample.text
            fields["classification"] = sample.group == "invite" ? "invite" : "product"
            XCTAssertEqual(record.page, .paste)
            XCTAssertEqual(record.group, sample.group)
            XCTAssertEqual(record.details, fields, sample.id)
            XCTAssertEqual(record.passed, expected != nil, sample.id)
        }
        for group in groups {
            let stats = PasteStatistics(records: records, group: group)
            XCTAssertEqual(stats.observed, expected == nil ? 0 : 5)
            XCTAssertEqual(stats.unavailable, expected == nil ? 5 : 0)
        }
    }

    func testEveryRoundDetectsAgainAndMissingMiddleRoundNeverBorrowsObservations() async throws {
        let session = makeSession()
        defer { session.stop() }
        let replies: [Observations?] = [observations(offset: 0), nil, observations(offset: 1)]
        var seen: [UIPasteboard.Name] = []
        var versions: [Int] = []
        for (index, reply) in replies.enumerated() {
            let records = await PasteSample.run(session: session) { board in
                seen.append(board.name)
                versions.append(board.changeCount)
                XCTAssertEqual(board.numberOfItems, 25)
                return reply
            }
            XCTAssertEqual(seen.count, index + 1, "每轮必须重新调用检测器一次")
            assertRecords(records, expected: reply)
        }
        XCTAssertEqual(try XCTUnwrap(seen.first), try XCTUnwrap(seen.dropFirst().first))
        XCTAssertEqual(try XCTUnwrap(versions.first), try XCTUnwrap(versions.dropFirst().first))
        session.stop()
        for name in Set(seen) {
            assertRemoved(name)
        }
    }

    func testTruncatedReversedOrOversizedResponseInvalidatesEntireBatch() async {
        let session = makeSession()
        defer { session.stop() }
        let full = observations(offset: 2)
        var calls = 0
        for reply in [Array(full.dropFirst().reversed()), full + Array(full.prefix(1))] {
            let records = await PasteSample.run(session: session) { _ in
                calls += 1
                return reply
            }
            assertRecords(records, expected: nil)
        }
        XCTAssertEqual(calls, 2)
    }

    func testChangedBoardDuringDetectionDiscardsEvenCompleteObservationsAndRemovesBoard() async throws {
        let session = makeSession()
        defer { session.stop() }
        var seen: [UIPasteboard.Name] = []
        let records = await PasteSample.run(session: session) { board in
            seen.append(board.name)
            self.reorder(board)
            await Task.yield()
            return self.observations(offset: 3)
        }
        XCTAssertEqual(seen.count, 1)
        let name = try XCTUnwrap(seen.first)
        assertRecords(records, expected: nil)
        assertRemoved(name)
        XCTAssertFalse(session.active)
        XCTAssertNotEqual(acquire(session).name, name)
    }

    func testStoppedRoundFinishingLateCannotPublishOrRemoveTheNewBoard() async throws {
        let session = makeSession()
        defer { session.stop() }
        var oldName: UIPasteboard.Name?
        var newer: UIPasteboard?
        let records = await PasteSample.run(session: session) { board in
            oldName = board.name
            session.stop()
            newer = self.acquire(session)
            await Task.yield()
            return self.observations(offset: 1)
        }
        let old = try XCTUnwrap(oldName)
        let current = try XCTUnwrap(newer)
        XCTAssertNotEqual(current.name, old)
        assertRemoved(old)
        XCTAssertTrue(session.active)
        XCTAssertEqual(UIPasteboard(name: current.name, create: false)?.numberOfItems, 25)
        // 停止可以取消整轮，或把失效的一整轮标成不可用，旧结果都不能作为成功观测。
        if !records.isEmpty {
            assertRecords(records, expected: nil)
        }
        session.release(current, cancelled: false)
        XCTAssertEqual(acquire(session).name, current.name)
    }

    func testAlreadyCancelledRoundNeverStartsDetection() async {
        let session = makeSession()
        defer { session.stop() }
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await PasteSample.run(session: session) { _ in
                XCTFail("开始前已取消，不应调用检测器")
                return nil
            }
        }
        let records = await task.value
        XCTAssertTrue(task.isCancelled)
        XCTAssertTrue(records.isEmpty)
        XCTAssertFalse(session.active)
    }

    func testCancellationDuringDetectionDiscardsWholeBatchAndRemovesBoard() async throws {
        let session = makeSession()
        defer { session.stop() }
        var seen: [UIPasteboard.Name] = []
        let task = Task { @MainActor in
            await PasteSample.run(session: session) { board in
                seen.append(board.name)
                withUnsafeCurrentTask { $0?.cancel() }
                await Task.yield()
                return self.observations(offset: 4)
            }
        }
        let records = await task.value
        XCTAssertTrue(task.isCancelled)
        XCTAssertTrue(records.isEmpty)
        XCTAssertEqual(seen.count, 1)
        assertRemoved(try XCTUnwrap(seen.first))
        XCTAssertFalse(session.active)
    }
}

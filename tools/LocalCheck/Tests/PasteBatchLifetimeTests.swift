import Foundation
@testable import LocalCheck
import XCTest

/// 只记录工厂、样例和移除的顺序。取消发生在一次 observe 内，仍返回结果，以便检查调用方是否丢弃整批。
@MainActor
private final class RecordingBatchBoard: PasteBatchBoard {
    private(set) var events: [String] = []
    let missing: Set<String>
    let cancelAt: String?

    init(missing: Set<String> = [], cancelAt: String? = nil) {
        self.missing = missing
        self.cancelAt = cancelAt
    }

    func makeBoard() -> any PasteBatchBoard {
        events.append("make")
        return self
    }

    func observe(_ sample: PasteSample) async -> [String: String]? {
        events.append(sample.id)
        if sample.id == cancelAt {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        await Task.yield()
        guard !missing.contains(sample.id) else { return nil }
        return [
            "probableWebURL": String(sample.number.isMultiple(of: 2)),
            "probableWebSearch": String(sample.group == "invite"),
            "links": String(sample.number > 2),
        ]
    }

    func remove() {
        events.append("remove")
    }
}

@MainActor
final class PasteBatchLifetimeTests: XCTestCase {
    private let groups = ["tb_short", "tb_token", "jd", "pdd", "invite"]
    private let patterns = ["probableWebURL", "probableWebSearch", "links"]

    private var samples: [PasteSample] {
        groups.flatMap { group in (1...5).map { PasteSample(group: group, number: $0) } }
    }

    private func checkRecords(_ records: [LabRecord], missing: Set<String> = []) {
        XCTAssertEqual(records.count, 25)
        XCTAssertEqual(Set(records.compactMap { $0.details["text"] }).count, 25)
        for (record, sample) in zip(records, samples) {
            let failed = missing.contains(sample.id)
            var expected = [
                "classification": sample.group == "invite" ? "invite" : "product",
                "text": sample.text,
            ]
            if !failed {
                expected["probableWebURL"] = [2, 4].contains(sample.number) ? "true" : "false"
                expected["probableWebSearch"] = sample.group == "invite" ? "true" : "false"
                expected["links"] = sample.number <= 2 ? "false" : "true"
            }
            XCTAssertEqual(record.id, sample.id)
            XCTAssertEqual(record.page, .paste, sample.id)
            XCTAssertEqual(record.group, sample.group, sample.id)
            XCTAssertEqual(record.passed, !failed, sample.id)
            XCTAssertEqual(record.details, expected, sample.id)
        }
    }

    func testOneBoardForAllSamplesRemovedOnlyAfterLastObservation() async {
        let board = RecordingBatchBoard()
        let records = await PasteSample.run(makeBoard: { board.makeBoard() })
        XCTAssertEqual(board.events, ["make"] + samples.map(\.id) + ["remove"])
        checkRecords(records)
    }

    func testMissingObservationsKeepTheirOwnTextAndNeverReusePreviousMatches() async {
        let missing: Set = ["paste.tb_short.3", "paste.tb_short.4", "paste.invite.5"]
        let board = RecordingBatchBoard(missing: missing)
        let records = await PasteSample.run(makeBoard: { board.makeBoard() })
        XCTAssertEqual(board.events, ["make"] + samples.map(\.id) + ["remove"])
        checkRecords(records, missing: missing)
        XCTAssertEqual(PasteStatistics(records: records, group: "tb_short").observed, 3)
        XCTAssertEqual(PasteStatistics(records: records, group: "invite").unavailable, 1)
    }

    func testAllObservationsUnavailableStillRemovesOneBoardAndReportsEveryFailure() async {
        let missing = Set(samples.map(\.id))
        let board = RecordingBatchBoard(missing: missing)
        let records = await PasteSample.run(makeBoard: { board.makeBoard() })
        XCTAssertEqual(board.events, ["make"] + samples.map(\.id) + ["remove"])
        checkRecords(records, missing: missing)
    }

    func testCancellationDuringObservationDiscardsBatchAndRemovesBoardExactlyOnce() async {
        for count in [7, 25] {
            let expected = samples.prefix(count).map(\.id)
            let board = RecordingBatchBoard(cancelAt: expected.last)
            let task = Task { @MainActor in
                await PasteSample.run(makeBoard: { board.makeBoard() })
            }
            let records = await task.value
            XCTAssertTrue(task.isCancelled)
            XCTAssertTrue(records.isEmpty, "第 \(count) 条取消后不应返回结果")
            XCTAssertEqual(board.events, ["make"] + expected + ["remove"])
        }
    }

    func testPrecancelledBatchDoesNotCreateBoard() async {
        let board = RecordingBatchBoard()
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await PasteSample.run(makeBoard: { board.makeBoard() })
        }
        let records = await task.value
        XCTAssertTrue(task.isCancelled)
        XCTAssertTrue(records.isEmpty)
        XCTAssertTrue(board.events.isEmpty)
    }

    /// 同一进程连续调用生产入口。系统命中结果可不同，但每轮每条必须取得全部三项布尔观测。
    func testTenConsecutiveSystemBatchesReturnAll250CompleteObservations() async {
        for round in 1...10 {
            let records = await PasteSample.run()
            XCTAssertEqual(records.count, 25, "第 \(round) 轮")
            XCTAssertEqual(records.map(\.id), samples.map(\.id), "第 \(round) 轮顺序")
            for (record, sample) in zip(records, samples) {
                let context = "第 \(round) 轮 \(sample.id)"
                XCTAssertEqual(record.page, .paste, context)
                XCTAssertEqual(record.group, sample.group, context)
                XCTAssertEqual(record.details["text"], sample.text, context)
                XCTAssertEqual(
                    record.details["classification"],
                    sample.group == "invite" ? "invite" : "product",
                    context
                )
                XCTAssertTrue(record.passed, context)
                for key in patterns {
                    let raw = record.details[key]
                    XCTAssertTrue(raw == "true" || raw == "false", "\(context) 缺少系统观测 \(key)")
                }
            }
            for group in groups {
                let stats = PasteStatistics(records: records, group: group)
                XCTAssertEqual(stats.observed, 5, "第 \(round) 轮 \(group)")
                XCTAssertEqual(stats.unavailable, 0, "第 \(round) 轮 \(group)")
            }
        }
    }
}

@testable import LocalCheck
import XCTest

@MainActor
final class PasteStatisticsTests: XCTestCase {
    private let keys = ["probableWebURL", "probableWebSearch", "links"]

    func testEachModeUsesOnlyItsOwnHitsAndTheGroupsCompleteObservations() throws {
        let records = [
            row(1, modes(true, false, true)),
            row(2, modes(false, true, true), passed: false),
            row(3, modes(true, false, true)),
            row(4, [:], passed: false),
            row(1, modes(false, false, false), group: "tb_token"),
            row(5, modes(true, true, true), page: .share),
        ]
        let short = PasteStatistics(records: records, group: "tb_short")
        XCTAssertEqual(short.total, 4)
        XCTAssertEqual(short.observed, 3, "分类不符也应保留完整的系统观测")
        XCTAssertEqual(short.unavailable, 1, "超时样例留在总数中")
        for (key, expected) in zip(keys, [2, 1, 3]) {
            XCTAssertEqual(short.hits(key), expected, key)
            XCTAssertEqual(try XCTUnwrap(short.rate(key)), Double(expected) / 3, accuracy: 1e-12, key)
        }

        let token = PasteStatistics(records: records, group: "tb_token")
        XCTAssertEqual(token.total, 1)
        XCTAssertEqual(token.observed, 1)
        XCTAssertEqual(token.unavailable, 0)
        for key in keys {
            XCTAssertEqual(token.hits(key), 0, key)
            XCTAssertEqual(token.rate(key), 0, "有效观测全部未命中时应为零")
        }
    }

    func testOneMissingOrMalformedModeInvalidatesAllThreeMeasurements() {
        let valid = row(1, modes(false, false, false))
        let invalid: [String?] = [nil, "", "1", "TRUE", "false ", "timeout"]
        for brokenKey in keys {
            for value in invalid {
                var incomplete = modes(true, true, true)
                incomplete[brokenKey] = value
                let stats = PasteStatistics(records: [valid, row(2, incomplete)], group: "tb_short")
                XCTAssertEqual(stats.total, 2, brokenKey)
                XCTAssertEqual(stats.observed, 1, brokenKey)
                XCTAssertEqual(stats.unavailable, 1, brokenKey)
                for key in keys {
                    XCTAssertEqual(stats.hits(key), 0, "\(brokenKey) 无效时必须排除整条记录")
                    XCTAssertEqual(stats.rate(key), 0, key)
                }
            }
        }
    }

    func testNoCompleteObservationHasNoRateIncludingAllTimeoutsAndMissingGroups() {
        let records = [row(1, [:], passed: false), row(2, [:], passed: false)]
        for (group, total) in [("tb_short", 2), ("invite", 0)] {
            let stats = PasteStatistics(records: records, group: group)
            XCTAssertEqual(stats.total, total)
            XCTAssertEqual(stats.unavailable, total)
            XCTAssertEqual(stats.observed, 0)
            for key in keys {
                XCTAssertEqual(stats.hits(key), 0, key)
                XCTAssertNil(stats.rate(key), "没有分母时 \(key) 没有可报告的比率")
            }
        }
    }

    private func modes(_ url: Bool, _ search: Bool, _ links: Bool) -> [String: String] {
        ["probableWebURL": String(url), "probableWebSearch": String(search), "links": String(links)]
    }

    private func row(
        _ index: Int, _ observations: [String: String],
        group: String = "tb_short", page: LabPage = .paste, passed: Bool = true
    ) -> LabRecord {
        let id = "\(page.rawValue).\(group).\(index)"
        var details = observations
        details["text"] = "sample-\(id)"
        details["classification"] = passed ? "product" : "none"
        return LabRecord(id: id, page: page, group: group, passed: passed, details: details)
    }
}

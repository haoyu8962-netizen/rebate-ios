import Foundation
@testable import LocalCheck
import XCTest

@MainActor
final class StoreAcceptanceTests: XCTestCase {
    private let files = FileManager.default

    private func scratchDirectory() throws -> URL {
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func ordered(_ records: [LabRecord]) -> [LabRecord] {
        records.sorted { $0.id < $1.id }
    }

    func testPageReplacementPersistsWithoutAccumulatingOrLosingOtherPages() async throws {
        let directory = try scratchDirectory()
        defer { try? files.removeItem(at: directory) }
        let store = LabStore(directory: directory)
        XCTAssertTrue(store.records.isEmpty)
        let callback = await LabRunner.run(.callback)
        let jump = await LabRunner.run(.jump)
        XCTAssertEqual(callback.count, 9)
        XCTAssertEqual(jump.count, 5)
        try store.replace(callback)
        try store.replace(jump)
        let latest = await LabRunner.run(.jump)
        try store.replace(latest)
        let expected = ordered(callback + latest)
        XCTAssertEqual(ordered(store.records), expected)
        XCTAssertEqual(ordered(LabStore(directory: directory).records), expected)
    }

    func testInvalidOrCancelledBatchCannotOverwriteTheLastGoodRun() async throws {
        let directory = try scratchDirectory()
        defer { try? files.removeItem(at: directory) }
        let store = LabStore(directory: directory)
        let baseline = await LabRunner.run(.callback)
        let share = await LabRunner.run(.share)
        let jump = await LabRunner.run(.jump)
        try store.replace(baseline)
        let source = try XCTUnwrap(share.first { $0.id == "share.taobao.text" })
        var changed = source.details
        changed["text"] = "outside-sample-must-not-persist"
        let foreign = LabRecord(id: source.id, page: .share, group: source.group, passed: true, details: changed)
        let tampered = share.map { $0.id == source.id ? foreign : $0 }
        let extra = baseline.map { record -> LabRecord in
            var details = record.details
            details["state"] = "outside-sample-must-not-persist"
            return LabRecord(id: record.id, page: record.page, group: record.group, passed: record.passed,
                             details: details)
        }
        for invalid in [[], Array(share.dropLast()), share + [source], jump + tampered, extra] {
            try? store.replace(invalid)
            XCTAssertEqual(ordered(store.records), ordered(baseline))
            XCTAssertEqual(ordered(LabStore(directory: directory).records), ordered(baseline))
        }
        let outputs = try store.export()
        for path in [outputs.json, outputs.csv] {
            let content = try String(contentsOf: path, encoding: .utf8)
            XCTAssertFalse(content.contains("outside-sample-must-not-persist"))
        }
    }

    func testKnownIDsCannotCarryForeignValuesInsideAllowedFields() async throws {
        let directory = try scratchDirectory()
        defer { try? files.removeItem(at: directory) }
        let store = LabStore(directory: directory)
        for (page, key, value) in [
            (LabPage.paste, "text", "outside-sample"),
            (.callback, "result", "outside-sample"),
            (.jump, "events", #"[{"url":"https://outside.invalid/"}]"#),
        ] {
            let valid = await LabRunner.run(page)
            let first = try XCTUnwrap(valid.first)
            try store.replace(valid)
            let previous = ordered(store.records)
            var details = first.details
            details[key] = value
            let changed = LabRecord(id: first.id, page: first.page, group: first.group, passed: true, details: details)
            try? store.replace([changed] + Array(valid.dropFirst()))
            XCTAssertEqual(ordered(store.records), previous)
            XCTAssertEqual(ordered(LabStore(directory: directory).records), previous)
        }
    }

    func testExportRoundTripAndClearLeaveUnrelatedFilesAlone() async throws {
        let directory = try scratchDirectory()
        defer { try? files.removeItem(at: directory) }
        let keep = directory.appendingPathComponent("unrelated.json")
        let sentinel = Data("untouched".utf8)
        try sentinel.write(to: keep)
        let store = LabStore(directory: directory)
        var all: [LabRecord] = []
        for page in LabPage.allCases {
            let records = await LabRunner.run(page)
            all += records
        }
        XCTAssertEqual(all.count, 55)
        XCTAssertEqual(Set(all.map(\.id)).count, 55)
        try store.replace(all)
        let output = try store.export()
        XCTAssertNotEqual(output.json, output.csv)
        XCTAssertEqual(output.json.pathExtension, "json")
        XCTAssertEqual(output.csv.pathExtension, "csv")
        for url in [output.json, output.csv] {
            let root = directory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            XCTAssertTrue(url.isFileURL && url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root))
        }
        let json = try JSONDecoder().decode([LabRecord].self, from: Data(contentsOf: output.json))
        XCTAssertEqual(ordered(json), ordered(all))
        try checkCSV(output.csv, expected: all)

        let restored = LabStore(directory: directory)
        XCTAssertEqual(ordered(restored.records), ordered(all))
        try restored.clear()
        XCTAssertTrue(restored.records.isEmpty)
        XCTAssertTrue(LabStore(directory: directory).records.isEmpty)
        XCTAssertFalse(files.fileExists(atPath: output.json.path))
        XCTAssertFalse(files.fileExists(atPath: output.csv.path))
        XCTAssertEqual(try Data(contentsOf: keep), sentinel)
    }

    private func checkCSV(_ url: URL, expected: [LabRecord]) throws {
        let csv = try String(contentsOf: url, encoding: .utf8)
        let rows = try csvRows(csv)
        XCTAssertEqual(rows.first, ["id", "page", "group", "passed", "details"])
        XCTAssertEqual(rows.count, expected.count + 1)
        var seen = Set<String>()
        for row in rows.dropFirst() {
            guard row.count == 5 else {
                XCTFail("CSV 列数不对，检查逗号、引号与换行符的转义")
                return
            }
            let record = try XCTUnwrap(expected.first { $0.id == row[0] })
            XCTAssertTrue(seen.insert(record.id).inserted, record.id)
            XCTAssertEqual(row[1], record.page.rawValue)
            XCTAssertEqual(row[2], record.group)
            XCTAssertEqual(Bool(row[3].lowercased()), record.passed)
            let details = try JSONDecoder().decode([String: String].self, from: Data(row[4].utf8))
            XCTAssertEqual(details, record.details)
        }
    }

    // 按 CSV 引号和双引号转义读字段，不能用逗号拆含有 JSON 的列。
    private func csvRows(_ text: String) throws -> [[String]] {
        var chars = text.drop(while: { $0 == "\u{FEFF}" })
        var result: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        while let next = chars.popFirst() {
            if next == "\"" {
                if quoted, chars.first == "\"" {
                    chars.removeFirst()
                    field.append(next)
                } else {
                    quoted.toggle()
                }
            } else if !quoted, next == "," || next.isNewline {
                row.append(field)
                field = ""
                if next.isNewline {
                    result.append(row)
                    row = []
                }
            } else {
                field.append(next)
            }
        }
        if quoted {
            throw CocoaError(.fileReadCorruptFile)
        }
        if !row.isEmpty || !field.isEmpty {
            result.append(row + [field])
        }
        return result
    }
}

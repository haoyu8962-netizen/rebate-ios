import Foundation
@testable import LocalCheck
import XCTest

final class ExportRollbackTests: XCTestCase {
    private enum InjectedFailure: Error, Equatable {
        case beforeCSVReplacement
    }

    func testSecondReplacementFailureRestoresThePreviousPair() throws {
        try checkRollback(existingPair: true)
    }

    func testSecondReplacementFailureRemovesTheFirstNewFileOnInitialExport() throws {
        try checkRollback(existingPair: false)
    }

    private func checkRollback(existingPair: Bool) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }

        let json = directory.appendingPathComponent("LocalCheck.json")
        let csv = directory.appendingPathComponent("LocalCheck.csv")
        let oldJSON = Data(#"[{"id":"previous"}]"#.utf8)
        let oldCSV = Data("id\nprevious\n".utf8)
        let newJSON = Data(#"[{"id":"current"}]"#.utf8)
        let newCSV = Data("id\ncurrent\n".utf8)
        if existingPair {
            try oldJSON.write(to: json)
            try oldCSV.write(to: csv)
        }
        try Data("preserve".utf8).write(to: directory.appendingPathComponent("last-run.json"))
        try Data([0, 1, 2]).write(to: directory.appendingPathComponent(".unrelated.old"))
        let before = try snapshot(directory)
        var visits = 0

        let checkpoint: () throws -> Void = {
            visits += 1
            // 先证明第一份已经替换、第二份还没有，排除预检失败造成的假通过。
            XCTAssertEqual(try Data(contentsOf: json), newJSON)
            if existingPair {
                XCTAssertEqual(try Data(contentsOf: csv), oldCSV)
            } else {
                XCTAssertFalse(files.fileExists(atPath: csv.path))
            }
            throw InjectedFailure.beforeCSVReplacement
        }
        XCTAssertThrowsError(try LocalFiles.export(
            json: (json, newJSON), csv: (csv, newCSV), beforeCSVReplace: checkpoint
        )) { error in
            XCTAssertEqual(error as? InjectedFailure, .beforeCSVReplacement)
        }
        XCTAssertEqual(visits, 1)
        XCTAssertEqual(try snapshot(directory), before, "回滚后目录中所有文件和每个字节都应与导出前一致")
    }

    // 也检查点开头的临时文件和备份，不能只比较两个最终文件。
    private func snapshot(_ directory: URL) throws -> [String: Data] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        var contents: [String: Data] = [:]
        for name in names {
            contents[name] = try Data(contentsOf: directory.appendingPathComponent(name))
        }
        return contents
    }
}

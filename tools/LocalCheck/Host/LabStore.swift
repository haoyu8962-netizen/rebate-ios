import Foundation

/// 保存前和重新进入时都校验完整页。只允许内置样例，拒绝额外字段、截断批次和重复记录。
@MainActor
final class LabStore {
    private(set) var records: [LabRecord] = []
    var hasLocalFiles: Bool {
        [saved, json, csv].contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    private let directory: URL
    private var saved: URL {
        directory.appendingPathComponent("last-run.json")
    }

    private var json: URL {
        directory.appendingPathComponent("LocalCheck.json")
    }

    private var csv: URL {
        directory.appendingPathComponent("LocalCheck.csv")
    }

    init(directory: URL) {
        self.directory = directory
        guard let data = try? LocalFiles.read(saved),
              let rows = try? JSONDecoder().decode([LabRecord].self, from: data),
              let valid = Self.complete(rows), data == (try? Self.encode(valid)) else { return }
        records = valid
    }

    func replace(_ batch: [LabRecord]) throws {
        try Task.checkCancellation()
        guard let clean = Self.complete(batch) else { throw CocoaError(.fileReadCorruptFile) }
        let pages = Set(clean.map(\.page))
        let merged = LabPage.allCases.flatMap { page in
            (pages.contains(page) ? clean : records).filter { $0.page == page }
        }
        let data = try Self.encode(merged)
        try Task.checkCancellation()
        try LocalFiles.write(data, to: saved)
        records = merged
    }

    func export() throws -> (json: URL, csv: URL) {
        guard !records.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        let output = try Self.encode(records)
        let table = try Self.table(records)
        try LocalFiles.export(json: (json, output), csv: (csv, table))
        return (json, csv)
    }

    func clear() throws {
        for url in [json, csv, saved] where FileManager.default.fileExists(atPath: url.path) {
            try LocalFiles.remove(url)
        }
        records = []
    }

    private static func encode(_ rows: [LabRecord]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(rows)
    }

    private static func table(_ rows: [LabRecord]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var output = "id,page,group,passed,details\n"
        for row in rows {
            guard let fields = String(data: try encoder.encode(row.details), encoding: .utf8) else {
                throw CocoaError(.fileWriteInapplicableStringEncoding)
            }
            let values = [row.id, row.page.rawValue, row.group, String(row.passed), fields]
            output += values.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
                .joined(separator: ",") + "\n"
        }
        return Data(output.utf8)
    }

    private static func complete(_ batch: [LabRecord]) -> [LabRecord]? {
        guard !batch.isEmpty, batch.count <= 55, Set(batch.map(\.id)).count == batch.count else { return nil }
        var result: [LabRecord] = []
        for page in LabPage.allCases {
            let items = batch.filter { $0.page == page }
            if items.isEmpty {
                continue
            }
            let ids = page.sampleIDs
            guard items.count == ids.count else { return nil }
            for id in ids {
                guard let row = items.first(where: { $0.id == id }), valid(row) else { return nil }
                result.append(row)
            }
        }
        return result
    }

    private static func valid(_ row: LabRecord) -> Bool {
        switch row.page {
        case .share:
            guard let item = ShareFixture(row.id) else { return false }
            return row == item.record() || row == item.failed
        case .paste:
            return PasteSample.all.first { $0.id == row.id }?.accepts(row) == true
        case .jump:
            return JumpSample.allCases.first { $0.id == row.id }?.accepts(row) == true
        case .callback:
            return CallbackSample.allCases.first { $0.id == row.id }?.run() == row
        }
    }
}

extension LabPage {
    var sampleIDs: [String] {
        switch self {
        case .share: ShareFixture.ids
        case .paste: PasteSample.all.map(\.id)
        case .jump: JumpSample.allCases.map(\.id)
        case .callback: CallbackSample.allCases.map(\.id)
        }
    }
}

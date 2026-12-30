import Darwin
import Foundation

/// 应用与回显扩展各自使用自己的 Application Support。无共享容器，不做云端备份。
enum LocalFiles {
    static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("LocalCheck", isDirectory: true)
    }

    private static let limit = 512 * 1024

    private static func check(_ file: URL) throws {
        let parent = file.deletingLastPathComponent()
        let properties = try parent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard file.isFileURL, properties.isDirectory == true, properties.isSymbolicLink != true else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        if FileManager.default.fileExists(atPath: file.path) {
            let actual = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard actual.isRegularFile == true, actual.isSymbolicLink != true else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
        }
    }

    static func read(_ file: URL) throws -> Data {
        try check(file)
        let attributes = try file.resourceValues(forKeys: [.fileSizeKey])
        guard let size = attributes.fileSize, size <= limit else { throw CocoaError(.fileReadTooLarge) }
        return try Data(contentsOf: file)
    }

    static func write(_ data: Data, to file: URL) throws {
        guard file.isFileURL, data.count <= limit else { throw CocoaError(.fileWriteInvalidFileName) }
        var parent = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try check(file)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try parent.setResourceValues(flags)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
    }

    /// 两份结果全部准备好才替换。第二次替换失败时用同目录备份恢复旧文件，无需重新写入内容。
    static func export(
        json: (URL, Data), csv: (URL, Data), beforeCSVReplace: (() throws -> Void)? = nil
    ) throws {
        let directory = json.0.deletingLastPathComponent()
        guard directory == csv.0.deletingLastPathComponent(), json.0 != csv.0 else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try check(json.0)
        try check(csv.0)
        let base = directory.appendingPathComponent("." + UUID().uuidString)
        let first = base.appendingPathExtension("json")
        let second = base.appendingPathExtension("csv")
        let backup = base.appendingPathExtension("old")
        defer {
            try? remove(first)
            try? remove(second)
        }
        try write(json.1, to: first)
        try write(csv.1, to: second)
        let previous = FileManager.default.fileExists(atPath: json.0.path)
        if previous {
            try FileManager.default.copyItem(at: json.0, to: backup)
        }
        do {
            try replace(first, at: json.0)
        } catch {
            if previous {
                try? remove(backup)
            }
            throw error
        }
        do {
            try beforeCSVReplace?()
            try replace(second, at: csv.0)
        } catch {
            if previous {
                try replace(backup, at: json.0)
            } else {
                try remove(json.0)
            }
            throw error
        }
        if previous {
            try remove(backup)
        }
    }

    private static func replace(_ source: URL, at destination: URL) throws {
        try check(destination)
        guard rename(source.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func remove(_ file: URL) throws {
        try check(file)
        try FileManager.default.removeItem(at: file)
    }
}

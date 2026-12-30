import Foundation

/// 一次交给系统分享面板的内容（APP-13s F6）：图片文件按分享顺序（勾选先后），文字为当前文案（含编辑）。没有选图时只有文字。
public struct ShareHandoffRequest: Equatable, Sendable, Identifiable {
    public let id: Int
    public let text: String
    public let files: [URL]

    /// 交给系统的条目：图片文件在前（按序），文字在后。
    public var items: [Any] {
        files.map { $0 as Any } + [text as Any]
    }
}

/// 系统分享面板的结局：完成（用户选了去处）或取消 / 关闭。都不代表已送达。
public enum ShareHandoffOutcome: Equatable, Sendable {
    case completed
    case cancelled
    case failed
}

/// 把本页显示的那份图片字节按序写成应用缓存目录里的临时文件（每次交接一个新目录；下一次交接、离开页面时删掉上一次的）。
public struct ShareHandoffFiles: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// 应用缓存目录下的 share-handoff。
    public static func cachesDefault() -> ShareHandoffFiles {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return ShareHandoffFiles(root: caches.appendingPathComponent("share-handoff", isDirectory: true))
    }

    /// 写入一批（文件名带序号，扩展名按字节头判断）；返回与入参同序的文件地址。
    public func write(_ images: [Data], batch: String) throws -> [URL] {
        let directory = root.appendingPathComponent(batch, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try images.enumerated().map { offset, data in
            let url = directory.appendingPathComponent("\(offset + 1).\(Self.fileExtension(data))")
            try data.write(to: url, options: .atomic)
            return url
        }
    }

    /// 删掉某一批（不存在不算错）。
    public func remove(batch: String) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(batch, isDirectory: true))
    }

    /// 按字节头取扩展名：PNG / JPEG / GIF / WebP，认不出按 jpg。
    static func fileExtension(_ data: Data) -> String {
        let head = [UInt8](data.prefix(12))
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            return "png"
        }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) {
            return "jpg"
        }
        if head.starts(with: [0x47, 0x49, 0x46]) {
            return "gif"
        }
        if head.count >= 12, head.starts(with: [0x52, 0x49, 0x46, 0x46]), Array(head[8..<12]) == [
            0x57,
            0x45,
            0x42,
            0x50,
        ] {
            return "webp"
        }
        return "jpg"
    }
}

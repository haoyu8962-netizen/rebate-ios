import Foundation
import MeCore

/// 只下载从当前用户接口获取的短时链接。不传 API 凭证，不允许重定向，不启用 Cookie、缓存或浏览器。
enum CopyFileTransfer {
    enum Failure: Error { case invalidArchive }

    static var protection: [FileAttributeKey: Any] {
        [.protectionKey: FileProtectionType.complete]
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return config
    }

    static func download(_ url: URL) async throws -> CopyExportFile {
        try Task.checkCancellation()
        #if DEBUG
        if let fixture = try DebugCopyFile.sample(url) {
            return fixture
        }
        #endif
        let session = URLSession(configuration: configuration())
        defer { session.invalidateAndCancel() }
        let (temporary, response) = try await session.download(
            for: URLRequest(url: url),
            delegate: CopyTransferDelegate()
        )
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
              let type = http.mimeType, ["application/zip", "application/octet-stream",
                                         "application/x-zip-compressed"].contains(type.lowercased()) else {
            throw Failure.invalidArchive
        }
        return try prepare(temporary)
    }

    /// 只保留加密压缩包，从不在 App 中解压或收集提取码。文件名不包含账号、路径或服务端标识。
    static func prepare(_ temporary: URL) throws -> CopyExportFile {
        try CopyArchive.verify(temporary)
        let manager = FileManager.default
        var folder = CopyExportFile.folder
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: protection)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
        let target = CopyExportFile.destination()
        try manager.moveItem(at: temporary, to: target)
        do {
            try manager.setAttributes(protection, ofItemAtPath: target.path)
            #if !targetEnvironment(simulator)
            let applied = try manager.attributesOfItem(atPath: target.path)[.protectionKey]
            guard applied as? FileProtectionType == .complete else { throw Failure.invalidArchive }
            #endif
            try Task.checkCancellation()
            guard let file = CopyExportFile(local: target) else { throw Failure.invalidArchive }
            return file
        } catch {
            try? manager.removeItem(at: target)
            throw error
        }
    }

    /// 上次进程在系统文件选择器中被终止时，下一次启动只清本模块的临时文件。
    static func removeLeftovers() {
        let manager = FileManager.default
        let folder = CopyExportFile.folder
        for file in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            CopyExportFile(local: file)?.discard()
        }
    }
}

private final class CopyTransferDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

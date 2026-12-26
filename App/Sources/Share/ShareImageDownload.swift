import Foundation
import ImageIO
import Trade
import UniformTypeIdentifiers

/// 仅下载一次，供预览、分享和明确点选的保存复用。无 Cookie、缓存、凭据或重定向。
final class ShareImageDownload: NSObject, URLSessionTaskDelegate {
    static let byteLimit = 10 * 1024 * 1024
    private static let types = [
        "image/png": UTType.png.identifier,
        "image/jpeg": UTType.jpeg.identifier,
        "image/webp": UTType.webP.identifier,
    ]

    static func sessionConfig(timeout: TimeInterval) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-CouliFakeLoginServer") {
            var fakes: [AnyClass] = [DebugFakeShareImages.self, DebugFakeSearchImages.self]
            if DebugFakeProductCards.isActive {
                fakes.append(DebugFakeProductImages.self)
            }
            config.protocolClasses = fakes + (config.protocolClasses ?? [])
        }
        #endif
        return config
    }

    static func acceptable(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
            && (url.port == nil || url.port == 443) && url.absoluteString.utf8.count <= 2048
    }

    @concurrent
    static func fetch(_ url: URL, timeout: TimeInterval = 15, limit: Int = byteLimit) async throws -> Data {
        guard acceptable(url) else { throw ShareImageIssue.downloadFailed }
        guard timeout > 0 else { throw ShareImageIssue.timeout }
        try Task.checkCancellation()
        let session = URLSession(configuration: sessionConfig(timeout: min(15, timeout)),
                                 delegate: ShareImageDownload(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            return try await withTaskCancellationHandler {
                let (bytes, response) = try await session.bytes(from: url)
                let mime = try check(response, url: url, limit: limit)
                var data = Data()
                for try await byte in bytes {
                    guard data.count < limit else { throw ShareImageIssue.tooLarge }
                    if data.count.isMultiple(of: 8192) {
                        try Task.checkCancellation()
                    }
                    data.append(byte)
                }
                try Task.checkCancellation()
                try validate(data, mime: mime, limit: limit)
                return data
            } onCancel: {
                session.invalidateAndCancel()
            }
        } catch let error as URLError where error.code == .timedOut {
            throw ShareImageIssue.timeout
        } catch let issue as ShareImageIssue {
            throw issue
        } catch {
            try Task.checkCancellation()
            throw ShareImageIssue.downloadFailed
        }
    }

    static func check(_ response: URLResponse, url: URL, limit: Int) throws -> String {
        guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ShareImageIssue.downloadFailed
        }
        guard response.expectedContentLength <= limit else { throw ShareImageIssue.tooLarge }
        guard let mime = response.mimeType?.lowercased(), types[mime] != nil else {
            throw ShareImageIssue.unsupportedType
        }
        return mime
    }

    /// 不信任 Content-Length、扩展名或 MIME。只收能解码的一帧静图，限制解压后的像素数。
    static func validate(_ data: Data, mime: String, limit: Int = byteLimit) throws {
        guard data.count <= limit else { throw ShareImageIssue.tooLarge }
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete else { throw ShareImageIssue.decodeFailed }
        guard let expected = types[mime], CGImageSourceGetType(source) as String? == expected,
              CGImageSourceGetCount(source) == 1 else { throw ShareImageIssue.unsupportedType }
        guard let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int else { throw ShareImageIssue.decodeFailed }
        guard (1...4096).contains(width), (1...4096).contains(height) else { throw ShareImageIssue.tooLarge }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard CGImageSourceCreateImageAtIndex(source, 0, options) != nil,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw ShareImageIssue.decodeFailed
        }
    }

    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
                    newRequest _: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

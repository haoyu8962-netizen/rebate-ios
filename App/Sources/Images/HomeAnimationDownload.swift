import Foundation
import HomeCore

/// 只取契约中通过校验的摘要 URL。静态资源不需要用户凭据，禁止重定向和系统自动缓存未校验数据。
enum HomeAnimationDownload {
    private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
                        newRequest _: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 8
        return config
    }

    static func storagePolicy(_ response: URLResponse, for url: URL) -> URLCache.StoragePolicy? {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
              http.expectedContentLength <= HomePopupAnimation.maxBytes else { return nil }
        let control = http.value(forHTTPHeaderField: "Cache-Control")?.lowercased().filter { !$0.isWhitespace } ?? ""
        let denied = ["no-store", "private", "no-cache", "max-age=0", "max-age=\"0\""].contains(where: control.contains)
        return denied ? .notAllowed : .allowed
    }

    @concurrent
    static func fetch(_ url: URL) async -> CachedURLResponse? {
        guard url.scheme == "https", url.user == nil, url.password == nil, !Task.isCancelled else { return nil }
        let session = URLSession(configuration: configuration(), delegate: RejectRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let policy = storagePolicy(response, for: url) else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard !Task.isCancelled, data.count < HomePopupAnimation.maxBytes else { return nil }
                data.append(byte)
            }
            return CachedURLResponse(
                response: response,
                data: data,
                userInfo: nil,
                storagePolicy: policy
            )
        } catch {
            return nil
        }
    }
}

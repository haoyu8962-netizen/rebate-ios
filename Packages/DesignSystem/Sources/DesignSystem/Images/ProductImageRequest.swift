import Foundation
import ImageIO
import UIKit

/// HTTPS 公共图片使用自己的会话和缓存，不携带 App 的请求头、身份或 Cookie。
struct ProductImageRequest: Hashable, Sendable {
    let url: URL
    let pixels: Int

    init?(_ url: URL?, pixels: Int) {
        guard let url, Self.acceptable(url), pixels > 0 else { return nil }
        self.url = url
        self.pixels = [128, 320, 640, 1280, 2048].first { $0 >= pixels } ?? 2048
    }

    static func acceptable(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }

    static let byteLimit = 10 * 1024 * 1024

    static func configuration(cache: URLCache) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.default
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = cache
        config.requestCachePolicy = .useProtocolCachePolicy
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.httpMaximumConnectionsPerHost = 4
        config.httpAdditionalHeaders = ["Accept": "image/*"]
        return config
    }

    @concurrent
    func load(session: URLSession) async -> ProductImageResult? {
        guard !Task.isCancelled else { return nil }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, let last = http.url, Self.acceptable(last),
                  http.statusCode == 200, http.mimeType?.lowercased().hasPrefix("image/") == true,
                  http.expectedContentLength <= Self.byteLimit else {
                bytes.task.cancel()
                return nil
            }
            var data = Data()
            data.reserveCapacity(max(0, Int(http.expectedContentLength)))
            for try await byte in bytes {
                guard data.count < Self.byteLimit, !Task.isCancelled else {
                    bytes.task.cancel()
                    return nil
                }
                data.append(byte)
            }
            guard !Task.isCancelled, let image = decode(data) else { return nil }
            return ProductImageResult(image: image, lifetime: Self.lifetime(http))
        } catch {
            return nil
        }
    }

    /// 读元数据不展开原图，按目标像素缩图后再交给主线程。相册保存走独立原图校验。
    func decode(_ data: Data) -> UIImage? {
        let metadata = [kCGImageSourceShouldCache: false] as CFDictionary
        guard !data.isEmpty, data.count <= Self.byteLimit,
              let source = CGImageSourceCreateWithData(data as CFData, metadata),
              CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, metadata) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...16384).contains(width), (1...16384).contains(height),
              width * height <= 60_000_000 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), pixels),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        return UIImage(cgImage: image)
    }

    /// 短期复用解码结果，不将需要重新验证的响应或临时私有资源保存在解码缓存。
    static func lifetime(_ response: HTTPURLResponse) -> TimeInterval {
        let control = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
        let directives = control.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        var lifetime: TimeInterval = 300
        for directive in directives {
            let pair = directive.split(separator: "=", maxSplits: 1)
            guard let name = pair.first?.trimmingCharacters(in: .whitespaces) else { continue }
            if ["no-cache", "no-store", "private"].contains(name) {
                return 0
            }
            if name == "max-age" {
                guard pair.count == 2, let seconds = Int(pair[1].trimmingCharacters(in: .whitespaces)) else { return 0 }
                lifetime = min(lifetime, TimeInterval(seconds))
            }
        }
        if response.value(forHTTPHeaderField: "Expires") != nil, !control.contains("max-age") {
            return 0
        }
        let age = max(0, TimeInterval(response.value(forHTTPHeaderField: "Age") ?? "0") ?? 0)
        return max(0, lifetime - age)
    }
}

struct ProductImageResult: Sendable {
    let image: UIImage
    let lifetime: TimeInterval
}

final class ProductImageSessionPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, ProductImageRequest.acceptable(url) else {
            completionHandler(nil)
            return
        }
        var next = URLRequest(url: url)
        next.httpShouldHandleCookies = false
        next.setValue("image/*", forHTTPHeaderField: "Accept")
        completionHandler(next)
    }
}

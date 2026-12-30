import CryptoKit
import Foundation

/// 劳务协议全文的取文（与 Android LaborTextFetcher 同口径）：按契约 text_url 取回，核对摘要后交出。
/// - 只取 https、地址里不带用户名 / 密码，主机不限（全文在 CDN 上），完整性靠摘要核对；
/// - 10 秒超时、不跟随重定向、只收 200、上限 1 MiB；不带登录令牌、签名头与设备标识，不用 Cookie 与缓存；
/// - 按取回的**原始字节**算 sha256（小写 hex），与服务端给的 text_sha256 相等才交出；
/// - 正文按 UTF-8 纯文本原样显示，见 `LaborText`。
/// 取不到一律返回 nil（不可签）。本文件不打印任何内容。
struct LaborTextFetcher {
    static let maxBytes = 1024 * 1024
    static let timeout: TimeInterval = 10

    var configuration: @Sendable () -> URLSessionConfiguration = { .ephemeral }

    func fetch(_ address: String, expectedSha256: String) async -> String? {
        guard let url = Self.allowed(address), let data = await download(url) else { return nil }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == expectedSha256 else { return nil }
        return LaborText.display(data)
    }

    static func allowed(_ address: String) -> URL? {
        guard let url = URL(string: address), url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    private func download(_ url: URL) async -> Data? {
        let config = configuration()
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = Self.timeout
        config.timeoutIntervalForResource = Self.timeout
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.expectedContentLength <= Int64(Self.maxBytes) else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard data.count < Self.maxBytes else { return nil }
                data.append(byte)
            }
            return data
        } catch {
            return nil
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
                        newRequest _: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

/// 协议正文的显示：后台下发的是 UTF-8 纯文本（BR-WDR-31「后台发布与下发」），显示、核对、签署是同一份。
enum LaborText {
    /// 原样显示，不看响应头的类型与字符集，也不转换 HTML：同一份字节、同一个摘要必须永远显示成同样的文字，否则用户签的和看到的会不一样。
    /// 不是 UTF-8 或没有可读文字：nil。
    static func display(_ data: Data) -> String? {
        guard let decoded = String(data: data, encoding: .utf8) else { return nil }
        let text = decoded.hasPrefix("\u{FEFF}") ? String(decoded.dropFirst()) : decoded
        let shown = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return shown.isEmpty ? nil : shown
    }
}

import CryptoKit
import Foundation

/// 劳务协议全文的取文（与 Android LaborTextFetcher 同口径）：按契约 text_url 取回，核对摘要后交出。
/// - 只取 https、地址里不带用户名 / 密码，主机不限（全文在 CDN 上），完整性靠摘要核对；
/// - 10 秒超时、不跟随重定向、只收 200、上限 1 MiB；不带登录令牌、签名头与设备标识，不用 Cookie 与缓存；
/// - 按取回的**原始字节**算 sha256（小写 hex），与服务端给的 text_sha256 相等才交出；
/// - 后台下发的是纯文本，原样显示；只有响应头写明 text/html 才转成纯文字（不经 WebView，不执行脚本、不加载外部资源）。
/// 取不到一律返回 nil（不可签）。本文件不打印任何内容。
struct LaborTextFetcher {
    static let maxBytes = 1024 * 1024
    static let timeout: TimeInterval = 10

    var configuration: @Sendable () -> URLSessionConfiguration = { .ephemeral }

    func fetch(_ address: String, expectedSha256: String) async -> String? {
        guard let url = Self.allowed(address), let raw = await download(url) else { return nil }
        let digest = SHA256.hash(data: raw.data).map { String(format: "%02x", $0) }.joined()
        guard digest == expectedSha256 else { return nil }
        return LaborText.display(raw.data, mimeType: raw.mimeType, charset: raw.charset)
    }

    static func allowed(_ address: String) -> URL? {
        guard let url = URL(string: address), url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    private struct Raw {
        let data: Data
        let mimeType: String?
        let charset: String?
    }

    private func download(_ url: URL) async -> Raw? {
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
            return Raw(data: data, mimeType: LaborText.mimeType(http.value(forHTTPHeaderField: "Content-Type")),
                       charset: http.textEncodingName)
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

/// 协议正文的解码与 HTML → 纯文字。
enum LaborText {
    /// 响应头 Content-Type 里的类型（去掉参数、转小写）。只认响应头，不用系统按内容猜的类型。
    static func mimeType(_ header: String?) -> String? {
        header?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// 解不出或没有可读文字：nil。不按内容猜 HTML：用户签的摘要按原文算，猜错会把正文里尖括号中的金额、条款删掉。
    static func display(_ data: Data, mimeType: String?, charset: String?) -> String? {
        guard let decoded = String(data: data, encoding: encoding(charset)) else { return nil }
        let text = decoded.hasPrefix("\u{FEFF}") ? String(decoded.dropFirst()) : decoded
        let shown = mimeType == "text/html" ? plain(text) : text.trimmingCharacters(in: .whitespacesAndNewlines)
        return shown.isEmpty ? nil : shown
    }

    /// 缺省 UTF-8；按 IANA 名认其它字符集。
    private static func encoding(_ charset: String?) -> String.Encoding {
        guard let charset else { return .utf8 }
        let found = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
        guard found != kCFStringEncodingInvalidId else { return .utf8 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(found))
    }

    /// 去掉不展示的段，块级元素换行，列表项加点，最后才还原实体（正文里写成实体的尖括号不会被当成标签）。
    static func plain(_ html: String) -> String {
        var text = html
        for (pattern, replacement) in [
            (#"(?is)<!--.*?-->"#, ""),
            (#"(?is)<(head|script|style|title)\b[^>]*>.*?</\1\s*>"#, ""),
            (#"\s+"#, " "),
            (#"(?i)<br\s*/?>"#, "\n"),
            (#"(?i)<li\b[^>]*>"#, "\n• "),
            (#"(?i)</(td|th)\s*>"#, " "),
            (#"(?i)</?(p|div|h[1-6]|ul|ol|tr|table|section|article|header|footer|blockquote)\b[^>]*>"#, "\n\n"),
            (#"(?s)</?[a-zA-Z!][^>]*>"#, ""),
        ] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        text = entities(text)
        text = text.replacingOccurrences(of: #"[ \t]*\n[ \t]*"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ldquo": "“", "rdquo": "”",
        "lsquo": "‘", "rsquo": "’", "mdash": "—", "ndash": "–", "hellip": "…", "middot": "·", "yen": "¥",
        "copy": "©", "reg": "®", "times": "×", "ensp": " ", "emsp": " ",
    ]

    /// 单遍还原（`&amp;lt;` 得到 `&lt;`，不二次还原）；不认识的实体原样留下。
    private static func entities(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]+);") else {
            return text
        }
        var result = ""
        var last = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text), let name = Range(match.range(at: 1), in: text) else {
                continue
            }
            result += text[last..<whole.lowerBound]
            result += character(String(text[name])) ?? String(text[whole])
            last = whole.upperBound
        }
        return result + text[last...]
    }

    private static func character(_ name: String) -> String? {
        guard name.hasPrefix("#") else { return named[name] }
        let digits = name.dropFirst()
        let hex = digits.first == "x" || digits.first == "X"
        let value = hex ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
    }
}

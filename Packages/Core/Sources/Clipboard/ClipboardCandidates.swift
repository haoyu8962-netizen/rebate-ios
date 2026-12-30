import Foundation

/// FU-CLIP K01–K03。只接受包内渠道。配置可以停用渠道或删除规则，不能新增域名。
public struct ClipboardLimits: Equatable, Sendable {
    static let providers = [
        "taobao.com": "taobao", "tb.cn": "taobao", "tmall.com": "taobao",
        "jd.com": "jd", "3.cn": "jd", "pinduoduo.com": "pdd", "yangkeduo.com": "pdd",
    ]
    /// nil 沿用包内平台，空集合表示全部停用。
    public let platforms: Set<String>?
    let removeHosts: Set<String>
    let tokensEnabled: Bool

    public init(platforms: [String]? = nil, removeHosts: [String] = [], tpwdEnabled: Bool = true) {
        let bundled = Set(Self.providers.values)
        self.platforms = platforms.map { bundled.intersection($0) }
        self.removeHosts = Set(removeHosts.map { $0.lowercased() })
        tokensEnabled = tpwdEnabled && self.platforms?.contains("taobao") != false
    }

    public static func fromFeatures(_ features: [String: Any]) -> Self {
        let flags = features["flags"] as? [String: Any]
        let clipboard = features["clipboard"] as? [String: Any]
        let enabled = clipboard?["enabled"] as? [String: Any]
        let permitted = Set(providers.values).filter { platform in
            ClipboardReadPolicy.flag(flags?["clipboard.enabled." + platform]) != false
                && ClipboardReadPolicy.flag(enabled?[platform]) != false
        }
        return permitted == Set(providers.values) ? Self() : Self(platforms: Array(permitted))
    }
}

public struct ClipboardHostCheck: Equatable, Sendable {
    public let platform: String?
    public let reasonRaw: String?
    public let host: String?
    public let displayKey: String?
    public let hasPathOrQuery: Bool

    public var allowed: Bool {
        platform != nil
    }

    private static func reject(_ reason: String) -> Self {
        Self(platform: nil, reasonRaw: reason, host: nil, displayKey: nil, hasPathOrQuery: false)
    }

    /// 先看原始 authority，避免解析器把端口、用户信息、转义或主机名变换藏起来。保留原链接用于请求。
    public static func check(_ raw: String, limits: ClipboardLimits = ClipboardLimits()) -> Self {
        guard let colon = raw.firstIndex(of: ":"), let parts = URLComponents(string: raw),
              let scheme = parts.scheme?.lowercased() else { return reject("unparsable") }
        guard scheme == "http" || scheme == "https" else { return reject("scheme") }
        let rest = raw[colon...].dropFirst()
        guard rest.hasPrefix("//"), !rest.contains("\\") else { return reject("unparsable") }
        let authority = rest.dropFirst(2).prefix { !"/?#".contains($0) }
        guard !authority.isEmpty else { return reject("unparsable") }
        if authority.contains("@") {
            return reject("userinfo")
        }
        if authority.hasPrefix("[") {
            return reject("ip")
        }
        if authority.contains(":") {
            return reject("port")
        }
        let lower = authority.lowercased()
        let host = lower.hasSuffix(".") ? String(lower.dropLast()) : lower
        return verifyHost(host, suffix: rest.dropFirst(2 + authority.count), limits: limits)
    }

    private static func verifyHost(_ host: String, suffix: Substring, limits: ClipboardLimits) -> Self {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if let last = labels.last, last.range(of: #"^(?:[0-9]+|0x[0-9a-f]*)$"#, options: .regularExpression) != nil {
            return reject("ip")
        }
        guard labels.count >= 2, host.utf8.count <= 253,
              labels.allSatisfy({ validLabel($0) }) else { return reject("host_invalid") }
        for (domain, platform) in ClipboardLimits.providers where host == domain || host.hasSuffix("." + domain) {
            guard limits.platforms?.contains(platform) != false, !limits.removeHosts.contains(domain) else {
                return reject("not_allowed")
            }
            let label = domain == "tmall.com" ? "tmall" : platform
            return Self(platform: platform, reasonRaw: nil, host: host, displayKey: "platform.tag." + label,
                        hasPathOrQuery: !suffix.isEmpty && suffix != "/")
        }
        return reject("not_allowed")
    }

    private static func validLabel(_ label: Substring) -> Bool {
        !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
            && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
}

/// 只把本机识别出的 URL 和口令交给解析接口。展示信息不含查询串、路径和口令原文。
public struct ClipboardCandidate: Equatable, Sendable {
    public let kindRaw: String
    public let platform: String
    public let raw: String
    public let displayKey: String
    public let display: String?
    public var labelRaw: String {
        kindRaw == "url" ? "link" : "tpwd"
    }

    private static let tokens = #"(?<![a-zA-Z0-9])([￥¥$€£₤₳¢₴₰])(?![0-9]+\1)[A-Za-z0-9]{8,16}\1(?![a-zA-Z0-9])"#
        + #"|/CZ[0-9]{4} [A-Za-z0-9]{8,16}/"#

    private static func spans(_ pattern: String, in text: String) -> [(NSRange, String)] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { item in
            guard let span = Range(item.range, in: text) else { return nil }
            return (item.range, String(text[span]))
        }
    }

    static func tokenSpans(_ text: String, limits: ClipboardLimits) -> [(NSRange, String)] {
        limits.tokensEnabled ? spans(tokens, in: text) : []
    }

    /// 先过滤再按原顺序截取。手动查返利页需要先给出条数与重复提示，调用方可取过滤后的全部结果。
    public static func extract(
        _ text: String, rules: ClipboardRules, shareDomains: [String], capped: Bool = true
    ) -> [Self] {
        guard ClipboardText.canScan(text), ClipboardText.length(text) <= rules.maxLength else { return [] }
        let urls = spans(ClipboardText.linkPattern, in: text)
        var hits: [(Int, Self)] = []
        for (range, raw) in urls {
            let check = ClipboardHostCheck.check(raw, limits: rules.limits)
            guard let platform = check.platform, let key = check.displayKey, let host = check.host,
                  !ClipboardClassifier.inviteLanding(raw, shareDomains: shareDomains),
                  eligible(raw, host: host) else { continue }
            hits.append((range.location,
                         Self(kindRaw: "url", platform: platform, raw: raw, displayKey: key,
                              display: host + (check.hasPathOrQuery ? "/…" : ""))))
        }
        for (range, raw) in tokenSpans(text, limits: rules.limits) {
            guard !urls.contains(where: { NSIntersectionRange($0.0, range).length > 0 }) else { continue }
            hits.append((range.location, Self(kindRaw: "tpwd", platform: "taobao", raw: raw,
                                              displayKey: "platform.tag.taobao", display: nil)))
        }
        let count = capped ? max(0, rules.maxUploadLinks) : hits.count
        return hits.sorted { $0.0 < $1.0 }.prefix(count).map(\.1)
    }

    /// 用当前配置逐条复核已经提取的片段。只允许原来的链接、口令和最后一行的安全商品名。
    /// 其中任一条已被停用时，不在用户不知情的情况下缩短或重组重试请求。
    public static func allowsUpload(_ payload: String, rules: ClipboardRules, shareDomains: [String]) -> Bool {
        guard ClipboardText.canScan(payload), ClipboardText.length(payload) <= rules.maxLength else { return false }
        let rows = payload.components(separatedBy: "\n")
        let candidates = extract(payload, rules: rules, shareDomains: shareDomains, capped: false)
        guard !candidates.isEmpty, candidates.count <= rules.maxUploadLinks,
              rows.starts(with: candidates.map(\.raw)) else { return false }
        if rows.count == candidates.count {
            return true
        }
        guard rows.count == candidates.count + 1, let last = rows.last else { return false }
        return ClipboardText.productTitleHint(last, extracted: true) == last
    }

    /// 主站域名也可能出现在账号登录页或授权回跳里，这些不是商品链接。
    private static func eligible(_ raw: String, host: String) -> Bool {
        let accountSites = ["login", "passport", "auth", "oauth", "account", "accounts"]
        guard let first = host.split(separator: ".").first, !accountSites.contains(String(first)),
              let url = URLComponents(string: raw) else { return false }
        guard !(url.queryItems ?? []).contains(where: {
            privateFields.contains($0.name.lowercased()) || containsAccountField($0.value)
        }) else { return false }
        return !containsAccountField(url.fragment)
    }

    private static let privateFields: Set<String> = [
        "access_token", "refresh_token", "id_token", "authorization", "password", "passwd",
        "session", "sessionid", "session_id", "cookie", "auth_code", "verification_code", "sms_code",
        "mobile", "phone_number", "openid", "email",
    ]

    /// 不展开或访问跳转地址。只在本机检查已解码的嵌套参数与片段，命中则整条舍弃。
    private static func containsAccountField(_ value: String?) -> Bool {
        guard let value else { return false }
        let lower = (value.removingPercentEncoding ?? value).lowercased()
        return privateFields.contains { lower.contains($0 + "=") }
    }
}

import Foundation

/// BR-TEXT-26。动效仅允许同一素材来源的独立摘要文件，不能用它替换必备静态图。
public struct HomePopupAnimation: Hashable, Sendable {
    public static let maxBytes = 300 * 1024
    public let url: URL
    public let digest: String

    public init?(_ payload: Any?, fallback: String) {
        guard let fields = payload as? [String: String], fields.count == 2,
              let digest = fields["sha256"], digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let raw = fields["url"], raw.hasPrefix("https://"), raw.utf8.count <= 2048,
              let url = URL(string: raw), url.scheme == "https", url.user == nil, url.password == nil,
              let origin = URL(string: fallback), origin.scheme == "https", let host = url.host, !host.isEmpty,
              host.lowercased() == origin.host?.lowercased(), (url.port ?? 443) == (origin.port ?? 443),
              url.query == nil, url.fragment == nil, url.lastPathComponent == digest + ".json",
              raw.hasSuffix("/" + digest + ".json") else { return nil }
        self.url = url
        self.digest = digest
    }
}

/// 由宿主在同意后提供。开始预取后不等待结果，不改变冷启动弹窗原有排期或阻挡规则。
public protocol HomePopupAnimationPreparing: HomeImageLoader {
    @MainActor func prepareAnimation(_ animation: HomePopupAnimation)
}

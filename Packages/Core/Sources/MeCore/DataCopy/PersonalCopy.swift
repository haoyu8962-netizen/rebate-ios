import CouliNetwork
import Foundation

/// BR-ID-40。列表只在当前页面内存中保存这三项，绝不接收列表中的链接或密码。
public struct PersonalCopy: Identifiable, Equatable, Sendable {
    public static let route = "DataCopy"
    public static let list = "listMyDataCopies"
    public static let download = "getMyDataCopyDownload"

    public let id: String
    public let generatedAt: Int64
    public let expiresAt: Int64

    private init?(_ item: [String: Any], now: Int64) {
        guard let id = item["copy_id"] as? String, (1...64).contains(id.utf8.count),
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                      (97...122).contains($0) || $0 == 45 || $0 == 95 }),
              let status = item["status"] as? String, status == "ready" || status == "delivered",
              item["delivery"] == nil || item["delivery"] as? String == "in_app_sms",
              let generated = (item["generated_at"] as? String).flatMap(MeTime.instant),
              let expires = (item["expires_at"] as? String).flatMap(MeTime.instant),
              expires > now, expires > generated else { return nil }
        self.id = id
        generatedAt = generated
        expiresAt = expires
    }

    public static func available(_ data: Data?, now: Int64) -> [PersonalCopy]? {
        guard let body = MeJson.object(data) as? [String: Any], let items = body["items"] as? [Any] else { return nil }
        var seen = Set<String>()
        return items.compactMap { ($0 as? [String: Any]).flatMap { Self($0, now: now) } }
            .sorted { $0.generatedAt > $1.generatedAt }
            .filter { seen.insert($0.id).inserted }
    }

    func downloadCall() -> ApiCall {
        ApiCall(operationId: Self.download, pathParams: ["id": id])
    }

    /// 仅在用户明确点击后、交给系统下载前短暂持有。原链接不能解码后重新拼接。
    func signedLocation(_ data: Data?, now: Int64, httpDate: Bool = false) -> URL? {
        guard let response = MeJson.object(data) as? [String: Any],
              let deadline = (response["url_expires_at"] as? String).flatMap(MeTime.instant),
              deadline > now, deadline <= expiresAt,
              // HTTP Date 只精确到秒。只在用该响应头时按整秒比较，避免误拒绝签发时间带毫秒的链接。
              httpDate ? deadline / 1000 - now / 1000 <= 300 : deadline - now <= 300_000,
              let raw = response["url"] as? String, raw.utf8.count <= 2048,
              let url = URL(string: raw), url.absoluteString == raw,
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, url.fragment == nil,
              let host = url.host?.lowercased(), host.contains("."), !host.hasSuffix(".local"),
              !host.hasSuffix(".localhost"), host.last?.isLetter == true,
              !url.path.isEmpty, url.query?.isEmpty == false else { return nil }
        return url
    }
}

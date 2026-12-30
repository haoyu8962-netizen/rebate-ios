import Foundation
import Generated

/// 以锁定提交的 home-schema.json 为准。发布页必带 ttl_sec，包内页和早期缓存仍采用旧格式。
/// 只把展示所需的字段交给视图。服务器已经做过人群筛选，客户端不自行推断用户画像。
enum HomePublishedSection {
    typealias Object = [String: Any]
    typealias Failure = HomeJson.DecodeFailure

    static func acceptsVersion(_ raw: Any?, platform: String) -> Bool {
        guard let minimum = (raw as? Object)?[platform] as? String else { return raw == nil }
        let parts = minimum.utf8.split(separator: 46, omittingEmptySubsequences: false)
        return minimum.utf8.count <= 32 && parts.count == 3 &&
            parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { (48...57).contains($0) } }
    }

    static func properties(_ json: Object, type: String, source: Object) throws -> Object {
        guard let id = json["id"] as? String, id.utf8.count <= 64,
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                      (97...122).contains($0) || $0 == 45 || $0 == 95
              }),
              let kind = source["kind"] as? String, let props = (json["props"] ?? Object()) as? Object,
              type == "banner" || json["ad_label"] == nil,
              validAudience(json["condition"]) else { throw Failure.reason("bad_value") }
        try validateSource(source, kind: kind, props: props)
        switch type {
        case "banner":
            return props.merging(["height_ratio": 0.4, "autoplay_ms": 0]) { original, _ in original }
        case "icon_grid":
            guard let rows = HomeValue.integer(props["rows"] ?? 1),
                  (1...4).contains(rows) else { throw Failure.reason("bad_value") }
            return props.merging(["columns": 4]) { original, _ in original }
        case "product_grid":
            return props.merging(["columns": 2]) { original, _ in original }
        default: return props
        }
    }

    private static func validAudience(_ value: Any?) -> Bool {
        guard let value else { return true }
        guard let values = value as? [String: String] else { return false }
        let keys: Set = ["login", "has_parent", "union_authorized", "has_order"]
        return values.allSatisfy { keys.contains($0.key) && ["any", "yes", "no"].contains($0.value) }
    }

    private static func validateSource(_ source: Object, kind: String, props: Object) throws {
        switch kind {
        case "api":
            // 公告只能走固定的 listArticles，不允许编排指定 path、URL 或携带静态条目。
            guard source.count == 1, props["items"] == nil else { throw Failure.reason("bad_value") }
        case "static":
            if props["items"] != nil, source["items"] != nil {
                throw Failure.reason("bad_value")
            }
        case "union_material":
            guard validChannels(source) else { throw Failure.reason("bad_value") }
        case "product_pool":
            guard HomeValue.text(source["pool_id"]) != nil, let limit = HomeValue.integer(source["limit"]),
                  (1...Int(Int32.max)).contains(limit) else { throw Failure.reason("bad_value") }
        default: throw Failure.reason("bad_value")
        }
    }

    private static func validChannels(_ source: Object) -> Bool {
        guard let channels = source["channels"] as? [[String: String]], !channels.isEmpty,
              Set(source.keys).isSubset(of: ["kind", "channels", "mix"]),
              (source["mix"] ?? "interleave") as? String == "interleave" else { return false }
        let platforms = Set(Platform.allCases.map(\.rawValue))
        var ids: Set<[String: String]> = []
        return channels.allSatisfy { channel in
            guard channel.count == 2, let platform = channel["platform"], platforms.contains(platform),
                  HomeValue.text(channel["channel_id"]) != nil else { return false }
            return ids.insert(channel).inserted
        }
    }

    static func accessibleName(_ value: Any?) -> String? {
        guard let raw = HomeValue.text(value), raw.unicodeScalars.count <= 40,
              !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return HomeValue.text(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

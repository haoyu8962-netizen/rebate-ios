import Foundation
import Generated

/// 03 §4.3。只将构建时从生产拉取的搜索开关带入发布包。联盟主机表由锁定契约生成。
/// 获取带签名的可信源、实际帮助链接、授权入口都必须等运行时配置。
enum ReleaseDefaults {
    static let name = "ReleaseSearch"

    private struct Snapshot: Decodable {
        let format: Int
        let source: String
        let appVersion: String
        let build: String
        let searchStatus: [String: String]
    }

    @MainActor
    static var bundled: String {
        #if DEBUG
        DebugConfigExample.json
        #else
        let url = Bundle.main.url(forResource: name, withExtension: "json")
        let data = url.flatMap { try? Data(contentsOf: $0) }
        let identity = AppNetwork.identity
        return resolve(data, version: identity.appVersion, build: identity.build)
        #endif
    }

    static func resolve(_ data: Data?, version: String, build: String) -> String {
        let platforms = Set(Platform.allCases.map(\.rawValue))
        let search: [String: String] = if let data, data.count <= 16_384, let snapshot = try? JSONDecoder().decode(
            Snapshot.self,
            from: data
        ),
            snapshot.format == 1, snapshot.source == "production", snapshot.appVersion == version,
            snapshot.build == build,
            !snapshot.searchStatus.isEmpty, Set(snapshot.searchStatus.keys).isSubset(of: platforms),
            snapshot.searchStatus.values.allSatisfy({ $0 == "on" || $0 == "off" }) {
            snapshot.searchStatus
        } else {
            [:]
        }
        let features: [String: Any] = [
            "search_status": search,
            "platform_status": Dictionary(uniqueKeysWithValues: platforms.map { ($0, "maintenance") }),
            "flags": [
                "agent.entry.visible": false, "clipboard.enabled.ios": false,
                "external_page.product_intercept": false, "external_page.union_host_block": true,
            ],
        ]
        var config: [String: Any] = ["features": features]
        if let table = try? JSONSerialization.jsonObject(with: Data(DefaultConfig.linkPatternsJson.utf8)) {
            config["link_patterns"] = table
        }
        guard let encoded = try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
        else { return "{}" }
        return String(data: encoded, encoding: .utf8) ?? "{}"
    }
}

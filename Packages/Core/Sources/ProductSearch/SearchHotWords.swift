import CouliNetwork
import Foundation

/// F-PROD-03 / 16：只有搜索页读取这份配置。命中候选目标后还需由 App 用当前路由、白名单和会话复核。
@MainActor
public final class SearchHotWords {
    public let keywords: [String]
    public let defaultWord: String?
    public let isCurrent: @MainActor () -> Bool
    private let routes: [String: [String: Any]]

    private init(_ words: [String], defaultWord: String?, routes: [String: [String: Any]],
                 isCurrent: @escaping @MainActor () -> Bool) {
        keywords = words
        self.defaultWord = defaultWord
        self.routes = routes
        self.isCurrent = isCurrent
    }

    public static func load(
        api: SearchApi, expected: RequestOwnership, isCurrent: @escaping @MainActor () -> Bool
    ) async -> SearchHotWords? {
        guard !Task.isCancelled, isCurrent() else { return nil }
        let result = await api.send(
            ApiCall(operationId: "getSearchHotWords"), isValid: { !Task.isCancelled }, expected: expected
        )
        guard !Task.isCancelled, isCurrent(), case let .success(data, _, _) = result,
              let response = JSON.parse(data) else { return nil }
        let words = parse(data)
        let placeholder = word(response["default_word"])
        var targets: [String: [String: Any]] = [:]
        for item in (response["keyword_routes"] as? [Any] ?? []).prefix(50) {
            guard let entry = JSON.object(item), let raw = word(entry["keyword"]),
                  let target = JSON.object(entry["target"]), let route = target["route"] as? String, !route.isEmpty
            else { continue }
            let key = raw.lowercased()
            if targets[key] == nil {
                targets[key] = target
            }
        }
        guard !words.isEmpty || placeholder != nil || !targets.isEmpty else { return nil }
        return SearchHotWords(words, defaultWord: placeholder, routes: targets, isCurrent: isCurrent)
    }

    /// 只去首尾空白；不可把两个词中间的多个空格合并后再跳转。
    public func shortcut(for raw: String) -> [String: Any]? {
        guard isCurrent() else { return nil }
        return routes[raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
    }

    private nonisolated static func word(_ value: Any?) -> String? {
        guard let raw = value as? String, (1...20).contains(raw.unicodeScalars.count),
              raw.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    nonisolated static func parse(_ data: Data?) -> [String] {
        guard let items = JSON.parse(data)?["hot_words"] as? [Any] else { return [] }
        var seen: Set<String> = []
        return items.prefix(10).compactMap { item in
            guard let raw = word(JSON.object(item)?["text"]) else { return nil }
            let keyword = SearchQuery.normalizeKeyword(raw)
            return seen.insert(keyword.lowercased()).inserted ? keyword : nil
        }
    }
}

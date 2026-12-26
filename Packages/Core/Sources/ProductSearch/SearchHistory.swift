import Combine
import Foundation

/// F-PROD-03：仅提交过的最近 20 个关键词。输入中的文本不写入，也不向服务端请求联想词。
@MainActor
public final class SearchHistory: ObservableObject {
    public static let limit = 20

    @Published public private(set) var keywords: [String] = [] {
        didSet { revision += 1 }
    }

    /// 确认框只能删除点击清空时的这份历史，换账号或期间写入的词不受旧确认影响。
    public private(set) var revision = 0
    public var onEdit: (([String]) -> Void)?
    public var onOpen: (() -> Void)?

    public init() {}

    public func replace(with saved: [String]) {
        var seen = Set<String>()
        let clean = saved.prefix(Self.limit).compactMap { item -> String? in
            guard let word = Self.word(item), seen.insert(word.lowercased()).inserted else { return nil }
            return word
        }
        if clean != keywords {
            keywords = clean
        }
    }

    private static func word(_ raw: String) -> String? {
        let normalized = SearchQuery.normalizeKeyword(raw)
        guard (1...100).contains(normalized.unicodeScalars.count),
              normalized.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return normalized
    }

    public func record(_ keyword: String) {
        guard let normalized = Self.word(keyword) else { return }
        replace(with: [normalized] + keywords.filter { $0.lowercased() != normalized.lowercased() })
        onEdit?(keywords)
    }

    public func suggestions(prefix: String, hot: [String]) -> [String] {
        guard let term = Self.word(prefix)?.lowercased() else { return [] }
        var seen = Set<String>()
        let matches = (keywords + hot).filter {
            let key = $0.lowercased()
            return key.hasPrefix(term) && seen.insert(key).inserted
        }
        return Array(matches.prefix(8))
    }

    public func clear() {
        keywords = []
        onEdit?([])
    }
}

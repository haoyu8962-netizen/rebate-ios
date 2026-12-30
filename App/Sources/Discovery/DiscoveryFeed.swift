import CouliNetwork
import Foundation
import Generated
import ProductSearch
import Trade

/// 榜单只接受配置列出的平台，类目只取本次榜源返回的 category_id。
struct DiscoveryFeed {
    typealias Object = [String: Any]
    struct Category: Identifiable {
        let id: String
        let name: String
    }

    struct Row: Identifiable {
        let platform: String
        let key: String
        var card: Object
        let rank: Int?
        let sales: String?
        let invalid: Bool
        /// 当前页接收时刻。只用于点击选品时复核已过去的时间，不写入业务参数。
        let received = ProcessInfo.processInfo.systemUptime
        var id: String {
            platform + ":" + key
        }

        var title: String {
            card["title"] as? String ?? ""
        }

        var detail: [String: String]? {
            guard !unavailable else { return nil }
            var params = ["platform": platform, "product_key": key]
            if let ref = card["item_ref"] as? String,
               (1...1024).contains(ref.unicodeScalars.count) {
                params["item_ref"] = ref
            }
            return params
        }

        var keyword: String? {
            let clean = SearchQuery.normalizeKeyword(title)
            return clean.isEmpty ? nil : String(clean.unicodeScalars.prefix(100))
        }
    }

    static let ranking = "HotRankList"
    static let favorites = "Favorites"
    static func platforms(_ features: Object?) -> [String] {
        var seen = Set<String>()
        let supported = Set(Platform.allCases.map(\.rawValue))
        return (features?["rank_platforms"] as? [String] ?? [])
            .filter { supported.contains($0) && seen.insert($0).inserted }
    }

    private(set) var platform: String?
    private(set) var category: String?
    private(set) var categories: [Category] = []
    private(set) var rows: [Row] = []
    private(set) var cursor: String?
    private(set) var channel: String?
    private var cursors = Set<String>()
    private var lastRank = 0

    init(platform: String? = nil) {
        self.platform = platform
    }

    mutating func select(_ id: String?) {
        guard id == nil || categories.contains(where: { $0.id == id }) else { return }
        let previous = categories
        self = Self(platform: platform)
        categories = previous
        category = id
    }

    func call() -> ApiCall {
        var parts: [String] = []
        if let platform {
            parts.append("platform=" + Self.encode(platform))
        }
        if let category {
            parts.append("category=" + Self.encode(category))
        }
        if let cursor {
            parts.append("cursor=" + Self.encode(cursor))
        }
        return ApiCall(operationId: platform == nil ? "listFavorites" : "getHotRank",
                       query: parts.isEmpty ? nil : parts.joined(separator: "&"))
    }

    static func encode(_ value: String) -> String {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: safe) ?? ""
    }

    /// 整页校验后再追加。旧榜源、错平台、伪造排名和循环游标不拼到已显示的数据里。
    mutating func append(_ data: Data?) -> Bool {
        guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? Object,
              let items = obj["items"] as? [Object], items.count <= (platform == nil ? 50 : 20),
              let next = obj["next_cursor"], next is NSNull || next is String else { return false }
        let token = next as? String
        if let token, token.isEmpty || cursors.contains(token) {
            return false
        }
        var page = self
        if let platform {
            guard page.addRank(obj, platform: platform, items: items) else { return false }
        } else {
            guard page.addFavorites(items) else { return false }
        }
        if let token {
            page.cursors.insert(token)
        }
        page.cursor = token
        self = page
        return true
    }

    private mutating func addRank(_ obj: Object, platform: String, items: [Object]) -> Bool {
        guard let source = obj["channel"] as? String, !source.isEmpty, channel == nil || source == channel,
              obj["notice_key"] as? String == "rank.notice",
              let filters = obj["categories"] as? [Object] else { return false }
        channel = source
        if category == nil, cursor == nil {
            var seen = Set<String>()
            categories = filters.compactMap { filter in
                guard let id = filter["category_id"] as? String, (1...64).contains(id.unicodeScalars.count),
                      let name = filter["name"] as? String, !name.isEmpty, seen.insert(id).inserted else { return nil }
                return Category(id: id, name: name)
            }
        }
        for item in items {
            guard let rank = item["rank"] as? NSNumber, CFGetTypeID(rank) != CFBooleanGetTypeID(),
                  !CFNumberIsFloatType(rank), rank.int64Value > Int64(lastRank),
                  rank.int64Value <= Int32.max, let card = item["product_card"] as? Object,
                  card["platform"] as? String == platform, let key = card["product_key"] as? String,
                  (3...128).contains(key.unicodeScalars.count), let title = card["title"] as? String,
                  !title.isEmpty else { return false }
            lastRank = rank.intValue
            rows.append(Row(
                platform: platform,
                key: key,
                card: card,
                rank: rank.intValue,
                sales: item["sales_text"] as? String,
                invalid: card["availability"] as? String == "off_shelf"
            ))
        }
        return true
    }

    mutating func patch(_ target: Object, _ transform: (Object) -> Object) {
        guard let ref = FavoriteTarget(card: target) else { return }
        for index in rows.indices where rows[index].target == ref {
            let live = rows[index].card
            guard live["link_id"] as? String == target["link_id"] as? String,
                  live["item_ref"] as? String == target["item_ref"] as? String,
                  CardPatch.revision(live) == CardPatch.revision(target) else { continue }
            let updated = transform(live)
            guard FavoriteTarget(card: updated) == ref else { continue }
            rows[index].card = updated
        }
    }

    /// 只收起本次明确买不了的卡，不递补榜单名次，也不把已收藏商品标成可批量删除。
    @MainActor mutating func refresh(using products: ProductSession) {
        rows.removeAll { products.stop($0.card) != nil }
        for index in rows.indices where !rows[index].unavailable {
            rows[index].card = products.displayed(rows[index].card)
        }
    }

    mutating func removeFavorites(_ targets: [FavoriteTarget]) {
        guard platform == nil else { return }
        let ids = Set(targets.map(\.id))
        rows.removeAll { ids.contains($0.id) }
    }

    private mutating func addFavorites(_ items: [Object]) -> Bool {
        var known = Set(rows.map(\.id))
        for item in items {
            guard let platform = item["platform"] as? String,
                  Platform.allCases.contains(where: { $0.rawValue == platform }),
                  let key = item["product_key"] as? String, (3...128).contains(key.unicodeScalars.count),
                  let flag = item["invalid"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(),
                  let card = item["product_card"] as? Object else { return false }
            let invalid = flag.boolValue || card["availability"] as? String == "off_shelf"
            if !flag.boolValue {
                guard card["platform"] as? String == platform, card["product_key"] as? String == key,
                      let title = card["title"] as? String, !title.isEmpty else { return false }
            }
            let safe = invalid ? card.filter { ["title", "image"].contains($0.key) } : card
            let row = Row(platform: platform, key: key, card: safe, rank: nil, sales: nil, invalid: invalid)
            if known.insert(row.id).inserted {
                rows.append(row)
            }
        }
        return true
    }
}

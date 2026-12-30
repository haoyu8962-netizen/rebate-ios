#if DEBUG
import CouliNetwork
import Foundation

extension DebugFakeSearch {
    static func discovery(_ path: String, _ query: [String: String]) -> Answer? {
        guard path == "/v1/rank/hot" || path == "/v1/me/favorites" else { return nil }
        let rank = path == "/v1/rank/hot"
        let mode = UserDefaults.standard.string(forKey: "CouliFakeDiscovery")
        if mode == "outage" {
            return Answer(code: 50304, data: "{}")
        }
        if mode == "unavailable", query["platform"] == "taobao" {
            return Answer(code: 50304, data: json(["reason": "rank_unavailable"]))
        }
        if mode == "error" {
            return Answer(code: 50401, data: "{}")
        }
        let platform = query["platform"] ?? "taobao"
        let page2 = query["cursor"] != nil
        var cards = page2 ? second(platform) : first(platform)
        if !page2, mode == "reprice", let price = DebugFakeTrade.product("tb:t-price") {
            cards = [price]
        }
        var data: [String: Any] = ["next_cursor": NSNull()]
        if !page2, mode != "empty" {
            data["next_cursor"] = "debug-page-two"
        }
        if rank {
            data["channel"] = "debug_" + platform
            data["notice_key"] = "rank.notice"
            data["categories"] = [["category_id": "daily", "name": "日常好物"]]
            let offset = page2 ? first(platform).count : 0
            data["items"] = cards.enumerated().map { index, card -> [String: Any] in
                var value = card
                if index == 0 {
                    value["ad_label"] = "推广"
                }
                if index == 1 {
                    value["availability"] = "off_shelf"
                }
                return ["rank": offset + index + 1, "sales_text": index == 0 ? "432" as Any : NSNull(),
                        "product_card": value]
            }
        } else {
            data["items"] = DebugFakeFavorites.shared.list(cards, platform: platform)
        }
        if mode == "empty" || (mode == "category" && query["category"] == "daily") {
            data["items"] = []
            data["next_cursor"] = NSNull()
        }
        return Answer(code: 0, data: json(data), delay: mode == "slow" ? 3 : 0.3)
    }
}

final class DebugFakeFavorites: @unchecked Sendable {
    static let shared = DebugFakeFavorites()
    private let lock = NSLock()
    private var removed = Set<String>()
    private var added = Set<String>()
    private let mode = UserDefaults.standard.string(forKey: "CouliFakeDiscovery")

    func saved(_ key: String) -> Bool {
        lock.withLock { added.contains(key) || (mode == "managed" && !removed.contains(key)) }
    }

    func list(_ cards: [[String: Any]], platform: String) -> [[String: Any]] {
        lock.withLock {
            cards.enumerated().compactMap { index, original -> [String: Any]? in
                guard let key = original["product_key"] as? String, !removed.contains(key) else { return nil }
                let invalid = index == 1
                var card = invalid ? original.filter { ["title", "image"].contains($0.key) } : original
                if mode == "managed", index == 2 {
                    card["rebate_basis"] = "no_rebate"
                }
                return ["platform": platform, "product_key": key, "invalid": invalid,
                        "favorited_at": "2026-12-05T01:00:00Z", "product_card": card]
            }
        }
    }

    func write(_ request: URLRequest, body: [String: Any]) -> DebugFakeOrders.Reply? {
        guard let url = request.url, url.path.hasPrefix("/v1/me/favorites/") else { return nil }
        let fail = DebugFakeOrders.Reply.answer(code: 20001, data: "{}", headers: [:], delay: 0.2)
        guard request.value(forHTTPHeaderField: HeaderNames.idempotencyKey)?.isEmpty == false,
              request.value(forHTTPHeaderField: "Authorization")?.isEmpty == false else { return fail }
        return lock.withLock {
            var result: [String: Any] = [:]
            switch request.httpMethod {
            case "PUT", "DELETE":
                let key = url.lastPathComponent
                guard let target = FavoriteTarget(platform: url.deletingLastPathComponent().lastPathComponent,
                                                  key: key) else { return fail }
                if request.httpMethod == "PUT" {
                    if mode == "full" {
                        return .answer(code: 20001, data: #"{"reason":"favorites_full"}"#, headers: [:], delay: 0.2)
                    }
                    added.insert(key)
                    removed.remove(key)
                    result = target.fields
                    result["favorited_at"] = "2026-12-26T01:00:00Z"
                } else {
                    removed.insert(key)
                    added.remove(key)
                }
            case "POST":
                guard url.lastPathComponent == "batch-delete", let items = body["items"] as? [[String: String]],
                      (1...100).contains(items.count),
                      items.allSatisfy({ $0.count == 2 && FavoriteTarget(card: $0) != nil }) else { return fail }
                let keys = items.compactMap { $0["product_key"] }
                removed.formUnion(keys)
                added.subtract(keys)
            default: return fail
            }
            return .answer(code: 0, data: DebugFakeSearch.json(result), headers: [:], delay: 0.45)
        }
    }
}
#endif

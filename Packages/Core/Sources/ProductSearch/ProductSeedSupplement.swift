import Foundation

/// parse 卡没有的详情专有字段（04 §8.3）。响应可能来自另一次取价，只补当前卡缺失的展示信息。
enum ProductSeedSupplement {
    typealias Card = [String: Any]

    static func merge(_ current: Card, _ fresh: Card, original: Card) -> Card? {
        guard let key = text(current["product_key"]), key == text(fresh["product_key"]),
              let platform = text(current["platform"]), platform == text(fresh["platform"]),
              eligible(current), eligible(fresh) else { return nil }

        var extra: Card = [:]
        let images = JSON.objects(fresh["images"]).compactMap { row in
            imageURL(row["url"]).map { ["url": $0] }
        }
        if !images.isEmpty {
            extra["images"] = Array(images.prefix(9))
        }
        extra["sales_text"] = text(fresh["sales_text"])

        if let name = text(current["shop_name"]), name == text(fresh["shop_name"]) {
            extra["shop_logo"] = imageURL(fresh["shop_logo"])
            let scores = shopScores(fresh)
            if !scores.isEmpty {
                extra["shop_scores"] = scores
            }
            if JSON.bool(fresh["shop_entry"]) == true {
                extra["shop_entry"] = true
            }
        }
        // 复核可能已经换了同额券，迟到的首屏补取不能恢复旧券期限。
        if current["coupon_end_at"] == nil,
           JSON.int64(current["client_card_rev"]) == JSON.int64(original["client_card_rev"]),
           JSON.string(current["quoted_at"]) == JSON.string(original["quoted_at"]) {
            extra["coupon_end_at"] = expiry(current, fresh)
        }
        guard !extra.isEmpty else { return nil }
        return current.merging(extra) { old, new in old is NSNull ? new : old }
    }

    private static func eligible(_ card: Card) -> Bool {
        JSON.string(card["availability"]) != "off_shelf" && JSON.string(card["rebate_basis"]) != "no_rebate"
    }

    private static func text(_ raw: Any?) -> String? {
        guard let value = JSON.string(raw), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return value
    }

    private static func imageURL(_ raw: Any?) -> String? {
        guard let value = text(raw), let url = URL(string: value), url.host?.isEmpty == false,
              url.scheme?.lowercased() == "https" else { return nil }
        return value
    }

    private static func shopScores(_ card: Card) -> [[String: String]] {
        var seen: Set<String> = []
        return JSON.objects(card["shop_scores"]).compactMap { row in
            guard let key = text(row["key"]), ["desc", "serv", "lgst", "level"].contains(key),
                  let value = text(row["value"]), seen.insert(key).inserted else { return nil }
            return ["key": key, "value": value]
        }
    }

    private static func expiry(_ current: Card, _ fresh: Card) -> String? {
        guard JSON.bool(current["client_price_pending"]) != true,
              let coupon = JSON.int64(current["coupon_fen"]), coupon > 0,
              coupon == JSON.int64(fresh["coupon_fen"]),
              let price = JSON.int64(current["final_price_fen"]), price > 0,
              price == JSON.int64(fresh["final_price_fen"]),
              let value = text(fresh["coupon_end_at"]) else { return nil }
        let formatter = ISO8601DateFormatter()
        if value.contains(".") {
            formatter.formatOptions.insert(.withFractionalSeconds)
        }
        return formatter.date(from: value) == nil ? nil : value
    }
}

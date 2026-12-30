import Foundation
import Generated

/// 店铺是详情附带的展示数据。能进入店铺与否只认当前这次详情的 shop_entry。
public struct ProductShop: Sendable, Equatable {
    public struct Score: Sendable, Equatable {
        public let key: String
        public let value: String
    }

    public struct Entry: Sendable, Equatable {
        public let platform: String
        public let productKey: String
        public let itemRef: String?
        public let name: String

        /// 复用授权、页面归属与超时处理。店铺请求独立于商品购买，不携带 link、场景或报价。
        var card: TradeObject {
            var value: TradeObject = [
                "product_key": productKey, "platform": platform, "shop_name": name, "shop_entry": true,
            ]
            value["item_ref"] = itemRef
            return value
        }

        func body(installed: String) -> String {
            var fields: TradeObject = ["platform": platform, "installed": installed]
            fields["item_ref"] = itemRef
            return TJSON.encode(fields)
        }
    }

    public let name: String
    public let platform: String
    public let logo: URL?
    public let scores: [Score]
    public let entry: Entry?

    public init?(_ product: TradeObject) {
        guard let name = Self.text(product["shop_name"]),
              let platform = Self.text(product["platform"]),
              let known = Platform(rawValue: platform), known != .unknown,
              product["availability"] as? String != "off_shelf" else { return nil }
        self.name = name
        self.platform = platform
        logo = platform == "pdd" ? Self.image(product["shop_logo"]) : nil
        scores = Self.scores(product, platform: platform)
        if TJSON.flag(product["shop_entry"]), let key = Self.text(product["product_key"]),
           !key.contains("/"), key != ".", key != "..",
           product["rebate_basis"] as? String != "no_rebate",
           product["availability"] as? String == "ok" {
            entry = Entry(platform: platform, productKey: key, itemRef: Self.text(product["item_ref"]), name: name)
        } else {
            entry = nil
        }
    }

    private static func text(_ value: Any?) -> String? {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }

    private static func image(_ raw: Any?) -> URL? {
        guard let raw = text(raw), raw.utf8.count <= 2048,
              let url = URL(string: raw), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil, url.port == nil || url.port == 443
        else { return nil }
        return url
    }

    private static func scores(_ product: TradeObject, platform: String) -> [Score] {
        let keys: [String] = switch platform {
        case "jd": ["level"]
        case "pdd": ["desc", "serv", "lgst"]
        default: []
        }
        var values: [String: String] = [:]
        for row in TJSON.objects(product["shop_scores"]) {
            guard let key = text(row["key"]), keys.contains(key), values[key] == nil else { continue }
            values[key] = text(row["value"])
        }
        return keys.compactMap { key in
            values[key].map { Score(key: key, value: $0) }
        }
    }
}

import Combine
import Foundation

/// 初查和购买时停止的文案、入口不同。成功的 open 即使金额为零也不属于停购。
public struct ProductStop: Equatable, Sendable {
    public enum Reason: Int, Sendable {
        case offShelf = 30141
        case jdUnsupported = 30121
        case noRebate = 30148

        public var messageKey: String {
            switch self {
            case .offShelf: "error.30141"
            case .jdUnsupported: "error.30121"
            case .noRebate: "no_rebate.notice"
            }
        }
    }

    public let reason: Reason
    public let platform: String
    public let productKey: String
    public let title: String?
    public let duringPurchase: Bool

    public var searchKey: String {
        title == nil ? "clipboard.search_by_name" : "btn.search_similar"
    }

    /// 只为站内搜索构造入参，不携带联盟链接、商品引用或归因信息。
    public var searchProduct: [String: Any] {
        var item: [String: Any] = ["platform": platform, "product_key": productKey]
        item["title"] = title
        return item
    }

    public init?(reason: Reason, platform: String, productKey: String, title: String?, duringPurchase: Bool) {
        guard !productKey.isEmpty, !platform.isEmpty, reason != .jdUnsupported || platform == "jd" else { return nil }
        self.reason = reason
        self.platform = platform
        self.productKey = productKey
        self.title = title.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        self.duringPurchase = duringPurchase
    }

    public init?(item: [String: Any], reason: Reason, duringPurchase: Bool) {
        guard let platform = item["platform"] as? String, let key = item["product_key"] as? String else { return nil }
        self.init(reason: reason, platform: platform, productKey: key, title: item["title"] as? String,
                  duringPurchase: duringPurchase)
    }

    public static func initialReason(_ item: [String: Any]) -> Reason? {
        if item["availability"] as? String == "off_shelf" {
            return .offShelf
        }
        if item["rebate_basis"] as? String == "no_rebate", !(item["tlj"] is [String: Any]) {
            return .noRebate
        }
        return nil
    }
}

/// BR-PRICE-08、14：只在当前会话记住确认过的停购及复核报价，不落盘。商品标识按平台隔离。
/// 报价只投影展示字段，保留各入口自己的 link_id、item_ref、归因、收藏及店铺状态。
@MainActor
public final class ProductSession: ObservableObject {
    private struct Key: Hashable {
        let platform: String
        let product: String

        init(_ platform: String, _ product: String) {
            self.platform = platform
            self.product = product
        }

        init?(_ item: [String: Any]) {
            guard let platform = item["platform"] as? String, !platform.isEmpty,
                  let product = item["product_key"] as? String, !product.isEmpty else { return nil }
            self.init(platform, product)
        }
    }

    /// 同商品复核只共享展示字段。不同入口的 cta 可含动作上下文，不能整段覆盖。
    private struct Quote {
        let fields: [String: Any]
        let date: Date?
        let button: String?

        @MainActor init(_ item: [String: Any]) {
            fields = item.filter { ProductSession.fields.contains($0.key) }
            date = ProductSession.date(item)
            let key = (item["cta"] as? [String: Any])?["text_key"] as? String
            button = key.flatMap { ProductSession.buyKeys.contains($0) ? $0 : nil }
        }

        func newer(than other: Date?) -> Bool {
            guard let other else { return true }
            guard let date else { return false }
            return date >= other
        }
    }

    private var stops: [Key: ProductStop] = [:]
    private var quotes: [Key: Quote] = [:]
    private var titles: [Key: String] = [:]
    private let updates = PassthroughSubject<String?, Never>()
    public var changes: AnyPublisher<String?, Never> {
        updates.eraseToAnyPublisher()
    }

    @Published public private(set) var version: UInt64 = 0

    public init() {}

    public func observe(_ listener: @escaping @MainActor (String?) -> Void) -> SearchObservation {
        let token = updates.sink { value in MainActor.assumeIsolated { listener(value) } }
        return SearchObservation { token.cancel() }
    }

    public func stop(platform: String, productKey: String) -> ProductStop? {
        stops[Key(platform, productKey)]
    }

    public func stop(_ item: [String: Any]) -> ProductStop? {
        Key(item).flatMap { stops[$0] }
    }

    public func rememberTitle(_ item: [String: Any]) {
        guard let key = Key(item), let title = item["title"] as? String,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if titles.count >= 512, titles[key] == nil, let first = titles.keys.first {
            titles.removeValue(forKey: first)
        }
        titles[key] = title
    }

    @discardableResult
    public func record(_ stop: ProductStop) -> ProductStop {
        let key = Key(stop.platform, stop.productKey)
        if let existing = stops[key] {
            return existing
        }
        let known = ProductStop(reason: stop.reason, platform: stop.platform, productKey: stop.productKey,
                                title: stop.title ?? titles[key], duringPurchase: stop.duringPurchase) ?? stop
        version &+= 1
        stops[key] = known
        quotes[key] = nil
        updates.send(stop.productKey)
        return known
    }

    public func initialStop(_ item: [String: Any]) -> ProductStop? {
        if let existing = stop(item) {
            return existing
        }
        guard let reason = ProductStop.initialReason(item),
              let stop = ProductStop(item: item, reason: reason, duringPurchase: false) else { return nil }
        return record(stop)
    }

    private static let buyKeys = ["btn.buy", "btn.buy.coupon"]
    private static let iso = ISO8601DateFormatter()
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter
    }()

    private static func date(_ item: [String: Any]) -> Date? {
        guard let raw = item["quoted_at"] as? String else { return nil }
        return iso.date(from: raw) ?? fractional.date(from: raw)
    }

    private static let fields: Set<String> = [
        "price_fen", "coupon_fen", "final_price_fen", "est_net_price_fen", "quoted_at",
        "rebate_basis", "rebate_min_fen", "rebate_max_fen", "benefit_tags", "disclaimer_keys",
        "client_price_pending", "client_provisional_rebate",
    ]

    public func reprice(_ item: [String: Any]) {
        guard let key = Key(item), stops[key] == nil, ProductStop.initialReason(item) == nil,
              !Self.fields.isDisjoint(with: item.keys) else { return }
        let quote = Quote(item)
        if let current = quotes[key] {
            guard quote.newer(than: current.date),
                  current.button != quote.button || !NSDictionary(dictionary: quote.fields).isEqual(to: current.fields)
            else { return }
        }
        version &+= 1
        quotes[key] = quote
        updates.send(key.product)
    }

    public func displayed(_ item: [String: Any]) -> [String: Any] {
        guard let key = Key(item), let quote = quotes[key], stops[key] == nil,
              ProductStop.initialReason(item) == nil, quote.newer(than: Self.date(item)) else { return item }
        var result = item
        if let button = quote.button, var cta = item["cta"] as? [String: Any],
           let existing = cta["text_key"] as? String, Self.buyKeys.contains(existing) {
            cta["text_key"] = button
            result["cta"] = cta
        }
        for field in Self.fields {
            if let value = quote.fields[field] {
                result[field] = value
            } else if field.hasPrefix("client_") {
                result[field] = nil
            }
        }
        return result
    }

    public func visible(_ item: [String: Any]) -> [String: Any]? {
        guard stop(item) == nil, ProductStop.initialReason(item) == nil else { return nil }
        return displayed(item)
    }

    public func clear() {
        guard !stops.isEmpty || !quotes.isEmpty || !titles.isEmpty else { return }
        version &+= 1
        stops.removeAll()
        quotes.removeAll()
        titles.removeAll()
        updates.send(nil)
    }
}

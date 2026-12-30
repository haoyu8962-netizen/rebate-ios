import Combine
import Foundation

/// 同一登录代次内的商品纠错。只留商品键、可用状态与复核过的展示字段，不保存原文、链接、佣金凭据或整张卡。
@MainActor
public final class ProductSessionUpdates {
    public typealias Card = [String: Any]

    private var unavailable: [String: ProductEntryNotice.Reason] = [:]
    private var quotes: [String: Card] = [:]
    let changed = PassthroughSubject<String, Never>()

    private let readGeneration: () -> UInt64
    private var owner: UInt64

    public init(generation: @escaping () -> UInt64 = { 0 }) {
        readGeneration = generation
        owner = generation()
    }

    /// 同账号重新登录也不沿用上次的报价。只清记录，不向观察者重放旧商品键。
    var generation: UInt64 {
        let current = readGeneration()
        if owner != current {
            unavailable.removeAll()
            quotes.removeAll()
            owner = current
        }
        return current
    }

    public func problem(for key: String) -> ProductEntryNotice.Reason? {
        _ = generation
        return unavailable[key]
    }

    /// 只接收首次识别的明确结论。购买过程中返利变为零仅对本次外跳生效。
    public func rememberEntry(_ card: Card) {
        guard let key = JSON.string(card["product_key"]), !key.isEmpty else { return }
        if JSON.string(card["availability"]) == "off_shelf" {
            mark(key, .offShelf)
        } else if JSON.string(card["rebate_basis"]) == "no_rebate" {
            mark(key, .noRebate)
        }
    }

    func mark(_ key: String, _ reason: ProductEntryNotice.Reason) {
        _ = generation
        guard !key.isEmpty, unavailable[key] != reason, unavailable[key] != .offShelf else { return }
        unavailable[key] = reason
        quotes[key] = nil
        changed.send(key)
    }

    func rememberPurchase(_ key: String, before: Card, after: Card) {
        _ = generation
        guard !key.isEmpty, JSON.string(after["product_key"]) == key, unavailable[key] == nil else { return }
        if JSON.string(after["availability"]) == "off_shelf" {
            mark(key, .offShelf)
            return
        }
        guard JSON.string(after["rebate_basis"]) != "no_rebate",
              JSON.int64(after["rebate_max_fen"]) != 0,
              let price = JSON.int64(after["final_price_fen"]), price > 0 else { return }
        // 同一报价的金额、券、返利和时刻成组替换。单独更新时刻会把上一次的旧价格标成最新。
        let last = quotes[key]
        if let latest = last.flatMap(Self.date), let incoming = Self.date(after), latest > incoming {
            return
        }
        guard Self.fields.contains(where: { before[$0] as? NSObject != after[$0] as? NSObject }) else { return }
        var patch = after.filter { Self.fields.contains($0.key) }
        // 识别卡不带券期限。未换券时保留其他页面已知的期限，换券却未得到新期限时明确清除旧值。
        if patch["coupon_end_at"] == nil {
            if !Self.sameCoupon(before, after) || JSON.string(before["coupon_end_at"]) != nil {
                patch["coupon_end_at"] = NSNull()
            } else if let last, Self.sameCoupon(last, after) {
                patch["coupon_end_at"] = last["coupon_end_at"]
            }
        }
        guard last.map({ !NSDictionary(dictionary: $0).isEqual(to: patch) }) ?? true else { return }
        quotes[key] = patch
        changed.send(key)
    }

    /// 取消购买后，旧复核仍会返回。以当前页和同会话其他页中较新的报价为准。
    /// 下架立即生效，同一时刻可以补齐券额。旧报价只推进本次转链标识和补取版本。
    func resolvePurchase(_ incoming: Card, current: Card) -> Card {
        guard let key = JSON.string(current["product_key"]), JSON.string(incoming["product_key"]) == key,
              JSON.string(incoming["availability"]) != "off_shelf" else { return incoming }
        guard JSON.string(current["availability"]) != "off_shelf" else { return current }
        let latest = applyingQuote(to: current)
        guard let kept = Self.date(latest), let received = Self.date(incoming), kept > received else {
            return incoming
        }
        var result = latest
        for field in ["link_id", "client_card_rev"] where incoming[field] != nil {
            result[field] = incoming[field]
        }
        return result
    }

    /// 对同一商品的旧报价应用购买复核，不覆盖服务端更新的报价。
    public func applyingQuote(to card: Card) -> Card {
        _ = generation
        guard JSON.string(card["availability"]) != "off_shelf",
              JSON.string(card["rebate_basis"]) != "no_rebate", JSON.int64(card["rebate_max_fen"]) != 0,
              let key = JSON.string(card["product_key"]), let patch = quotes[key] else { return card }
        if let date = Self.date(card), let updated = Self.date(patch), date > updated {
            return card
        }
        var result = card
        // 服务端缺省的字段移除旧值，显式 null 则保留，供本轮改价后的补取逻辑区分。
        for field in Self.fields {
            if field == "coupon_end_at", patch[field] == nil, Self.sameCoupon(card, patch) {
                continue
            }
            result[field] = patch[field]
        }
        return result
    }

    private static func sameCoupon(_ lhs: Card, _ rhs: Card) -> Bool {
        JSON.int64(lhs["coupon_fen"]) == JSON.int64(rhs["coupon_fen"])
            && JSON.int64(lhs["final_price_fen"]) == JSON.int64(rhs["final_price_fen"])
    }

    private static let fields = [
        "quoted_at", "price_fen", "coupon_fen", "final_price_fen", "est_net_price_fen",
        "rebate_basis", "rebate_min_fen", "rebate_max_fen", "benefit_tags", "disclaimer_keys",
        "client_price_pending", "client_provisional_rebate", "coupon_end_at",
    ]

    private static func date(_ card: Card) -> Date? {
        guard let value = JSON.string(card["quoted_at"]) else { return nil }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: value) {
            return date
        }
        iso.formatOptions.insert(.withFractionalSeconds)
        return iso.date(from: value)
    }
}

extension SearchController {
    /// 详情或购买复核时，同步已经在栈里的列表。已下架的行在原位置置灰，之后的新搜索不再带回。
    func applySessionChange(_ key: String) {
        guard !left, let productUpdates, snapshot.phase == .content || snapshot.phase == .empty else { return }
        var changed = false
        func refresh(_ cards: [[String: Any]]) -> [[String: Any]] {
            cards.compactMap { card in
                guard JSON.string(card["product_key"]) == key else { return card }
                changed = true
                switch productUpdates.problem(for: key) {
                case .offShelf:
                    var disabled = card
                    disabled["availability"] = "off_shelf"
                    return disabled
                case .noRebate:
                    return nil
                case nil:
                    return productUpdates.applyingQuote(to: card)
                }
            }
        }
        var result = snapshot
        result.items = refresh(result.items)
        result.fallbackItems = refresh(result.fallbackItems)
        guard changed else { return }
        result.phase = result.items.isEmpty ? .empty : .content
        result.stale = (result.items + result.fallbackItems).contains(where: ProductDetailState.stale)
        snapshot = result
    }
}

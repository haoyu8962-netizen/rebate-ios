import Foundation
import Generated

/// AC-S1-04。只恢复原生搜索卡与商品详情的普通购买，不接受路由传来的外跳参数。
public enum LoginPurchasePage: Equatable, Sendable {
    case search
    case detail(platform: String, productKey: String)

    public static let searchSpm = "Search.list.buy"
    public static let productSpm = "ProductDetail.bottom.buy"

    public var spm: String {
        switch self {
        case .search: Self.searchSpm
        case .detail: Self.productSpm
        }
    }

    func matches(platform: String, product: String) -> Bool {
        switch self {
        case .search: true
        case let .detail(expected, key): expected == platform && product == key
        }
    }

    static func known(_ spm: String?) -> Bool {
        spm == searchSpm || spm == productSpm
    }
}

/// 主动点击可以在检查期间发生。自动恢复必须等待本轮版本检查的结论。
public enum LoginPurchasePermission: Sendable {
    case allowed, waiting, discard
}

/// 场景只保留旧执行器和那次点击的标记。原始动作仍只在 Router 存一份，读取时受有效期、替换、退出和换号约束。
public struct LoginPurchaseMark: Codable, Equatable, Sendable {
    let owner: UUID
    let click: Int

    @MainActor
    public func discardIfCurrent(in pending: PurchasePending) {
        // 来源已彻底作废。即使暂缓也只清除这个标记对应的旧购买，不改变暂缓状态。
        guard let record = pending.peek(), matches(record) else { return }
        pending.clear()
    }

    func matches(_ record: TradeObject) -> Bool {
        click > 0 && record[PurchasePendingKeys.owner] as? String == owner.uuidString.lowercased()
            && record[PurchasePendingKeys.attempt] as? String == String(click)
            && record["kind"] as? String == PurchasePendingKeys.kindLogin
    }
}

/// 保存复核基准，避免重启后拿新卡替换原报价。改价与失券沿用同一套确认规则。
struct LoginPurchaseQuote {
    static let field = "login_quote_v1"
    let installed: String
    let spm: String
    let fields: TradeObject

    init?(attempt: PurchaseAttempt, spm: String?) {
        guard let spm, LoginPurchasePage.known(spm), !attempt.noRebate, !attempt.userAuthRetry,
              attempt.shop == nil, attempt.source?.request?.account == nil, attempt.linkId != nil,
              attempt.body == TJSON.encode(["installed": attempt.installed, "spm": spm]),
              attempt.card["availability"] as? String == Availability.ok.rawValue else { return nil }
        self.init(card: attempt.card, installed: attempt.installed, spm: spm)
    }

    init?(record: TradeObject, page: LoginPurchasePage) {
        guard let fields = TJSON.object(record[Self.field]), let installed = fields["installed"] as? String,
              fields["spm"] as? String == page.spm else { return nil }
        self.init(card: fields, installed: installed, spm: page.spm)
    }

    private init?(card: TradeObject, installed: String, spm: String) {
        guard [TradeConstants.installedTrue, TradeConstants.installedFalse, TradeConstants.installedUnknown]
            .contains(installed),
            let raw = card["rebate_basis"] as? String, let basis = RebateBasis(rawValue: raw), basis != .unknown,
            let price = TJSON.fen(card["price_fen"]), let coupon = TJSON.fen(card["coupon_fen"]),
            let final = TJSON.fen(card["final_price_fen"]), price >= 0, coupon >= 0, price >= coupon,
            price - coupon == final else { return nil }
        var values: TradeObject = [
            "price_fen": price, "coupon_fen": coupon, "final_price_fen": final,
            "rebate_basis": raw, "availability": Availability.ok.rawValue,
        ]
        let low = TJSON.fen(card["rebate_min_fen"])
        let high = TJSON.fen(card["rebate_max_fen"])
        if let low, let high, low >= 0, low <= high {
            values["rebate_min_fen"] = low
            values["rebate_max_fen"] = high
        } else if basis == .normal || !Self.emptyRebates(card) {
            return nil
        }
        fields = values
        self.installed = installed
        self.spm = spm
    }

    private static func emptyRebates(_ card: TradeObject) -> Bool {
        ["rebate_min_fen", "rebate_max_fen"].allSatisfy { card[$0] == nil || card[$0] is NSNull }
    }

    var params: TradeObject {
        fields.merging(["installed": installed, "spm": spm]) { _, value in value }
    }
}

@MainActor
struct LoginPurchaseRecovery {
    let mark: LoginPurchaseMark
    let page: LoginPurchasePage
    let allowed: @MainActor () -> Bool
    var signedSource: JumpSource?

    func attempt(record: TradeObject) -> PurchaseAttempt? {
        guard mark.matches(record), let quote = LoginPurchaseQuote(record: record, page: page),
              let platform = record["platform"] as? String, let known = Platform(rawValue: platform), known != .unknown,
              let key = record["product_key"] as? String, !key.isEmpty, page.matches(platform: platform, product: key),
              let link = record["link_id"] as? String, Self.identifier(link),
              let requestKey = record["idempotency_key"] as? String, Self.identifier(requestKey) else { return nil }
        var card = quote.fields
        card["platform"] = platform
        card["product_key"] = key
        card["link_id"] = link
        return PurchaseAttempt(
            click: mark.click, card: card, linkId: link, body: TJSON.encode([
                "installed": quote.installed,
                "spm": page.spm,
            ]),
            key: requestKey, noRebate: false, noRebateReason: nil, installed: quote.installed, userAuthRetry: false
        )
    }

    private static func identifier(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 256 && text != "." && text != ".."
            && text.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || [45, 46, 95, 126].contains($0)
            }
    }
}

import CouliNetwork
import Foundation
import Generated

/// BR-ATTR-05、10、11。只读分享报价不能当成打开者本人的商品报价。
public struct LinkLanding {
    public enum InvalidReason: String, Equatable, Sendable {
        case notFound = "link_landing.invalid_reason.not_found"
        case sharerUnavailable = "link_landing.invalid_reason.sharer_auth_invalid"

        public init?(code: Int, reason: String?) {
            switch (code, reason) {
            case (30144, _): self = .notFound
            case (30102, "sharer_auth_invalid"), (30111, "sharer_auth_invalid"): self = .sharerUnavailable
            default: return nil
            }
        }
    }

    public static let route = "LinkLanding"
    public let kind: LinkKind
    public let viewerIsSharer: Bool
    public let linkID: String
    public let platform: String
    public let card: TradeObject

    /// Id 有 64 字节的上限。绝不把 URL、路径、点段或查询参数当作 link_id。
    public static func read(_ id: String) -> ApiCall? {
        guard (1...64).contains(id.utf8.count), id.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { return nil }
        return ApiCall(operationId: "getLink", pathParams: ["link_id": id], fromProductCard: false)
    }

    public init?(data: Data?, requested id: String, signedIn: Bool) {
        guard let payload = TJSON.parse(data),
              let name = TJSON.string(payload["link_kind"]), let kind = LinkKind(rawValue: name), kind != .unknown,
              let owner = TJSON.bool(payload["viewer_is_sharer"]),
              var item = TJSON.object(payload["product_card"]),
              TJSON.string(item["link_id"]) == id else { return nil }
        item["quoted_at"] = payload["quoted_at"]
        self.init(item: item, kind: kind, owner: signedIn && kind == .share && owner)
    }

    private init?(item: TradeObject, kind: LinkKind, owner: Bool) {
        guard let link = TJSON.string(item["link_id"]), Self.read(link) != nil,
              let code = TJSON.string(item["platform"]), let platform = Platform(rawValue: code), platform != .unknown,
              let status = TJSON.string(item["availability"]),
              let availability = Availability(rawValue: status), availability != .unknown else { return nil }
        linkID = link
        self.platform = code
        self.kind = kind
        viewerIsSharer = owner
        card = Self.displayCard(item)
    }

    public func updating(_ target: TradeObject, transform: (TradeObject) -> TradeObject) -> Self? {
        guard TJSON.string(target["link_id"]) == linkID, TJSON.string(target["platform"]) == platform,
              TJSON.string(target["product_key"]) == TJSON.string(card["product_key"]) else { return nil }
        let next = transform(card)
        guard TJSON.string(next["platform"]) == platform,
              TJSON.string(next["product_key"]) == TJSON.string(card["product_key"]) else { return nil }
        return Self(item: next, kind: kind, owner: viewerIsSharer)
    }

    /// 只保留本页展示、复核和搜索相似所需字段。open 回来的返利、按钮、归因身份一律不进入落地页。
    static func displayCard(_ source: TradeObject) -> TradeObject {
        let allowed: Set<String> = [
            "link_id", "platform", "shop_type", "product_key", "title", "image", "price_fen", "coupon_fen",
            "final_price_fen", "availability", "is_presale", "quoted_at", "stale", "age_sec", "ad_label",
            CardPatch.revisionKey, CardPatch.pricePendingKey,
        ]
        var result = source.filter { allowed.contains($0.key) }
        for key in ["price_fen", "coupon_fen", "final_price_fen"] {
            if let amount = TJSON.fen(result[key]), amount >= 0 {
                result[key] = NSNumber(value: amount)
            } else {
                result[key] = NSNull()
            }
        }
        return result
    }
}

extension OpenPurchaseController {
    func callForPurchase(_ attempt: PurchaseAttempt) -> ApiCall {
        var call = attempt.apiCall
        if onLinkInvalid != nil {
            call.fromProductCard = false
        }
        return call
    }
}

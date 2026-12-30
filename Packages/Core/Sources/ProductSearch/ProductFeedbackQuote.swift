import CouliNetwork
import Foundation
import Generated

public enum ProductFeedbackReason: String, CaseIterable, Sendable {
    case price, rebate, info, other
}

/// F-PROD-15：只保存打开半屏时同一张详情卡上的必要字段。重试不读取之后切换的卡片或新报价。
struct ProductFeedbackQuote: Sendable {
    let platform: String
    let productKey: String
    let linkID: String
    let itemRef: String?
    let price: Int64
    let rebate: Int64?
    let quotedAt: String

    init?(_ product: [String: Any], platform: String, productKey: String, showsRebate: Bool) {
        guard let code = Platform(rawValue: platform), code != .unknown,
              JSON.string(product["platform"]) == platform,
              JSON.string(product["product_key"]) == productKey,
              Self.valid(productKey, length: 3...128),
              JSON.string(product["availability"]) != Availability.offShelf.rawValue,
              JSON.string(product["availability"]) != Availability.priceUnavailable.rawValue,
              let link = JSON.string(product["link_id"]), Self.valid(link, length: 1...64),
              let price = JSON.int64(product["final_price_fen"]), price >= 0,
              let quotedAt = JSON.string(product["quoted_at"]), Self.validTimestamp(quotedAt)
        else { return nil }
        self.platform = platform
        self.productKey = productKey
        linkID = link
        self.price = price
        self.quotedAt = quotedAt
        itemRef = JSON.string(product["item_ref"]).flatMap { Self.valid($0, length: 1...1024) ? $0 : nil }
        rebate = showsRebate ? Self.singleRebate(product) : nil
    }

    private static func valid(_ value: String, length: ClosedRange<Int>) -> Bool {
        length.contains(value.unicodeScalars.count)
            && value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
    }

    private static func validTimestamp(_ value: String) -> Bool {
        let formatter = ISO8601DateFormatter()
        if value.contains(".") {
            formatter.formatOptions.insert(.withFractionalSeconds)
        }
        return formatter.date(from: value) != nil
    }

    /// 与详情返利标签保持同一口径。契约只有一个可空金额，不取区间端点、不从券额或返后价推算。
    private static func singleRebate(_ product: [String: Any]) -> Int64? {
        let basis = JSON.string(product["rebate_basis"])
        let provisional = basis == nil && JSON.bool(product["client_provisional_rebate"]) == true
        guard basis == RebateBasis.normal.rawValue || basis == RebateBasis.priceCompareRisk.rawValue || provisional,
              JSON.string(product["no_rebate_cause"]) != "price_compare",
              let amount = JSON.int64(product["rebate_min_fen"]),
              amount > 0, amount == JSON.int64(product["rebate_max_fen"])
        else { return nil }
        return amount
    }

    func call(reason: ProductFeedbackReason, note: String) -> ApiCall? {
        var fields: [String: Any] = [
            "platform": platform,
            "link_id": linkID,
            "shown_final_price_fen": price,
            "shown_rebate_fen": rebate.map { $0 as Any } ?? NSNull(),
            "quoted_at": quotedAt,
            "reason": reason.rawValue,
            "note": note.isEmpty ? NSNull() : note as Any,
        ]
        if let itemRef {
            fields["item_ref"] = itemRef
        }
        guard let bytes = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let body = String(data: bytes, encoding: .utf8) else { return nil }
        return ApiCall(
            operationId: "submitProductFeedback", pathParams: ["product_key": productKey],
            body: body, idempotencyKey: UUID().uuidString.lowercased(), fromProductCard: false
        )
    }
}

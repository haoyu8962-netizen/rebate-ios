import CouliNetwork
import Foundation

public enum ProductFeedbackReason: String, CaseIterable, Sendable {
    case price
    case rebate
    case info
    case other

    public var textKey: String {
        "feedback.reason." + rawValue
    }
}

/// F-PROD-15 只上传页面实际可见的报价字段。没有单值时不取区间端点，不上传整张商品卡。
public struct ProductFeedbackQuote: Sendable, Equatable {
    public let platform: String
    public let productKey: String
    public let itemRef: String?
    public let linkId: String
    public let finalPriceFen: Int64
    public let rebateFen: Int64?
    public let quotedAt: String

    public init?(product: [String: Any], showingSingleRebate: Bool) {
        guard let platform = product["platform"] as? String, SearchTabs.candidates.contains(platform),
              let key = product["product_key"] as? String, !key.isEmpty,
              product["availability"] as? String != "off_shelf", !ProductDetailState.priceUnavailable(product),
              JSON.bool(product["client_price_pending"]) != true,
              let link = product["link_id"] as? String, (1...64).contains(link.unicodeScalars.count),
              let price = JSON.nonnegativeFen(product["final_price_fen"]),
              let quotedAt = product["quoted_at"] as? String, Self.validTime(quotedAt) else { return nil }
        self.platform = platform
        productKey = key
        if let ref = product["item_ref"] as? String, !ref.isEmpty {
            guard ref.unicodeScalars.count <= 1024 else { return nil }
            itemRef = ref
        } else {
            itemRef = nil
        }
        linkId = link
        finalPriceFen = price
        self.quotedAt = quotedAt
        if showingSingleRebate, let low = JSON.nonnegativeFen(product["rebate_min_fen"]),
           low == JSON.nonnegativeFen(product["rebate_max_fen"]), low > 0 {
            rebateFen = low
        } else {
            rebateFen = nil
        }
    }

    private static func validTime(_ value: String) -> Bool {
        let formatter = ISO8601DateFormatter()
        if formatter.date(from: value) != nil {
            return true
        }
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: value) != nil
    }

    func body(reason: ProductFeedbackReason, note: String) -> String? {
        var fields: [String: Any] = [
            "platform": platform, "link_id": linkId, "shown_final_price_fen": finalPriceFen,
            "shown_rebate_fen": rebateFen as Any? ?? NSNull(), "quoted_at": quotedAt, "reason": reason.rawValue,
        ]
        if let itemRef {
            fields["item_ref"] = itemRef
        }
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            fields["note"] = text
        }
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    var refresh: ApiCall {
        ApiCall(operationId: "getProduct", pathParams: ["product_key": productKey],
                query: itemRef.map { "item_ref=" + SearchQuery.encode($0) })
    }
}

import Foundation

/// 只校验 agent-stream.schema.json 要求的字段。重复编号、字段不全或类型不符时整卡降级。
enum AgentCardValidation {
    typealias Object = [String: Any]

    static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let int = number.int64Value
        return NSNumber(value: int) == number ? int : nil
    }

    private static func flag(_ value: Any?) -> Bool {
        guard let value = value as? NSNumber else { return false }
        return CFGetTypeID(value) == CFBooleanGetTypeID()
    }

    private static func hasText(_ value: Any?) -> Bool {
        guard let text = value as? String else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func optionalText(_ value: Any?) -> Bool {
        value is NSNull || value is String
    }

    private static func labels(_ value: Any?) -> Bool {
        guard let list = value as? [String] else { return false }
        return list.allSatisfy { hasText($0) }
    }

    private static func validAmounts(_ item: Object) -> Bool {
        let nullable = ["rebate_min_fen", "rebate_max_fen", "est_net_price_fen"]
        guard nullable.allSatisfy({ item[$0] is NSNull || integer(item[$0]) != nil }),
              ["price_fen", "coupon_fen", "final_price_fen"].allSatisfy({ integer(item[$0]) != nil }),
              ["normal", "price_compare_risk", "amount_unknown", "login_required"]
              .contains(item["rebate_basis"] as? String ?? "") else { return false }
        if item["tlj"] is NSNull {
            return true
        }
        guard let tlj = item["tlj"] as? Object else { return false }
        return integer(tlj["amount_fen"]) != nil && (integer(tlj["remain"]) ?? -1) >= 0 &&
            validKind(tlj["kind"])
    }

    private static func validKind(_ value: Any?) -> Bool {
        ["ours", "brand_open", "third_party", "unknown"].contains(value as? String ?? "")
    }

    static func product(_ item: Object) -> Bool {
        let nullable = ["title", "item_ref", "shop_type", "image", "shop_name", "spec_text", "ad_label"]
        let stock = ["ok", "off_shelf", "coupon_gone", "ref_expired", "price_unavailable", "unknown"]
        let platforms = ["jd", "taobao", "pdd", "meituan", "vip", "douyin", "eleme", "kuaishou", "suning"]
        let sources = ["taobao_union", "jd_union", "pdd_union"]
        guard nullable.allSatisfy({ optionalText(item[$0]) }),
              hasText(item["product_key"]), hasText(item["link_id"]), hasText(item["quoted_at"]),
              platforms.contains(item["platform"] as? String ?? ""),
              sources.contains(item["source"] as? String ?? ""),
              stock.contains(item["availability"] as? String ?? ""),
              ["matched", "relaxed", "spec_unconfirmed"].contains(item["match_tag"] as? String ?? ""),
              flag(item["stale"]), flag(item["is_presale"]), (integer(item["age_sec"]) ?? -1) >= 0,
              labels(item["benefit_tags"]), labels(item["disclaimer_keys"]),
              hasText((item["cta"] as? Object)?["text_key"]), validAmounts(item) else { return false }
        if let hint = item["price_spec_hint"], !(hint is NSNull) {
            guard ["price_from", "spec_uncertain"].contains(hint as? String ?? "") else { return false }
        }
        if let ref = item["item_ref"] as? String {
            return (1...1024).contains(ref.unicodeScalars.count)
        }
        return true
    }

    static func products(_ type: String, _ data: Object) -> [Object] {
        if type == "product_list", hasText(data["result_set_id"]),
           ["list", "grid"].contains(data["layout"] as? String ?? ""),
           let items = data["items"] as? [Object], (1...8).contains(items.count) {
            return items
        }
        guard type == "rebate_quote", let item = data["product"] as? Object, validKind(data["tlj_kind"])
        else { return [] }
        if data["material"] is NSNull {
            return [item]
        }
        guard let material = data["material"] as? Object,
              ["title_hint", "spec", "tpwd"].allSatisfy({ optionalText(material[$0]) }),
              ["conditions", "benefits"].allSatisfy({ labels(material[$0]) }),
              ["claimed_price_fen", "claimed_unit_price_fen"].allSatisfy({
                  material[$0] is NSNull || integer(material[$0]) != nil
              }) else { return [] }
        return [item]
    }
}

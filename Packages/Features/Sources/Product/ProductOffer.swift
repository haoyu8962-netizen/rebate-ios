import DesignSystem
import Foundation
import ProductSearch

/// 商品详情的展示数据。仅从同一张商品卡取已报价的字段，不从价格差反算券额、返利或返后价。
struct ProductOffer {
    let data: ProductCardData
    let platform: String
    let platformTitle: String
    let hasPrice: Bool
    let priceSuffix: String
    let coupon: Coupon?
    let specNote: String?
    let jdPlus: String?
    let notes: [String]
    let sales: String?
    let shop: Shop?
    let disclosure: [String]
    let stale: String?

    struct Coupon: Equatable {
        let before: Int64
        let discount: Int64
        let final: Int64
        let expires: String?
        let isPdd: Bool
    }

    struct Shop {
        let platform: String
        let name: String
        let logo: URL?
        let description: String
        let entryDescription: String
        let scores: [String]
    }

    init(product: [String: Any], mapping: ProductCardMapping, view: ProductDetailView,
         texts: SearchTexts, showJDPlusNote: Bool) {
        let data = mapping.data
        let code = data.platformCode ?? ""
        let badge = code == "taobao" && product["shop_type"] as? String == "tmall" ? "tmall" : code
        let platformTitle = Self.nonempty(texts.text("platform.tag." + badge)) ?? data.platformName
        let hasPrice = !view.priceUnavailable && data.priceUnavailableText == nil && data.rebate.kind != .unknown
        let hint = hasPrice ? product["price_spec_hint"] as? String : nil
        self.data = data
        platform = badge
        self.platformTitle = platformTitle
        self.hasPrice = hasPrice
        priceSuffix = hint == "price_from" ? texts.text("product.price_from") : ""
        coupon = hasPrice ? Self.coupon(product, data: data, texts: texts) : nil
        specNote = hint == "spec_uncertain" ? Self.nonempty(texts.text("spec_min_price_note")) : nil
        jdPlus = hasPrice && code == "jd" && showJDPlusNote ? Self.nonempty(texts.text("jd.plus_note")) : nil
        let skip = [texts.text("product.has_coupon"), data.price.presaleLabel, specNote, jdPlus].compactMap(\.self)
        notes = (data.notes + data.tags.map(\.text)).filter { !$0.isEmpty && !skip.contains($0) }
        if code == "pdd", let raw = Self.nonempty(product["sales_text"] as? String) {
            sales = Self.nonempty(texts.format("rank.sales.neutral", ["sales": raw]))
        } else {
            sales = nil
        }
        shop = Self.shop(product: product, name: mapping.shopName, platform: badge,
                         platformTitle: platformTitle, texts: texts)
        // R4 说明固定为价格口径与预估返利两句。改价后券额待补齐时用通用价格口径。
        let basis = coupon == nil ? "price_basis.general" : "price_basis"
        disclosure = hasPrice ? [basis, "rebate_estimate"].compactMap { Self.nonempty(texts.text($0)) } : []
        if view.stale, hasPrice {
            let quotedAt = Self.instant(product["quoted_at"]).map { millis in
                let time = CouliFormat.timeMinute(epochMillis: millis)
                let today = CouliFormat.timeMinute(epochMillis: Self.nowMillis)
                let stamp = time.suffix(time.prefix(10) == today.prefix(10) ? 5 : 11)
                return PriceTerms.priceFetchedAt + " " + stamp
            }
            let parts = [quotedAt, Self.nonempty(texts.text(ProductKeys.priceStale))].compactMap(\.self)
            stale = Self.nonempty(parts.joined(separator: PriceTerms.separator))
        } else {
            stale = nil
        }
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    private static var nowMillis: Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private static func instant(_ value: Any?) -> Int64? {
        guard let raw = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        let date = formatter.date(from: raw)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return (date ?? formatter.date(from: raw)).map { Int64($0.timeIntervalSince1970 * 1000) }
    }

    /// 必须同时具备明确的券及三个价格字段。改价后口径待补齐时沿用唯一已知的主价。
    private static func coupon(_ product: [String: Any], data: ProductCardData, texts: SearchTexts) -> Coupon? {
        guard !data.price.mainLabel.isEmpty, data.price.subLine != nil,
              !ProductCardMapper.pricePending(product),
              let before = fen(product["price_fen"]), let discount = fen(product["coupon_fen"]), discount > 0,
              let final = fen(product["final_price_fen"]) else { return nil }
        let expires = instant(product["coupon_end_at"]).flatMap { millis in
            let end = CouliFormat.timeListFuture(epochMillis: millis, nowEpochMillis: nowMillis)
            return nonempty(texts.format("coupon.valid_until", ["end_at": end]))
        }
        return Coupon(
            before: before,
            discount: discount,
            final: final,
            expires: expires,
            isPdd: data.platformCode == "pdd"
        )
    }

    private static func fen(_ raw: Any?) -> Int64? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              NSNumber(value: value.int64Value) == value else { return nil }
        return value.int64Value
    }

    private static func shop(product: [String: Any], name: String?, platform: String,
                             platformTitle: String, texts: SearchTexts) -> Shop? {
        guard let name = nonempty(name) else { return nil }
        let allowed = platform == "pdd" ? ["desc", "serv", "lgst"] : (platform == "jd" ? ["level"] : [])
        let rows = product["shop_scores"] as? [[String: Any]] ?? []
        let scores: [String] = rows.compactMap { row in
            guard let key = row["key"] as? String, allowed.contains(key),
                  let title = nonempty(texts.text("shop.score." + key)),
                  let value = nonempty(row["value"] as? String) else { return nil }
            return title + " " + value
        }
        let vars = ["platform_name": platformTitle, "shop_name": name]
        let label = nonempty(texts.format("shop.a11y", vars)) ?? name
        let entry = nonempty(texts.format("shop.a11y.enter", vars)) ?? label
        let logo = platform == "pdd" ? ProductImageSource.url(product["shop_logo"]) : nil
        return Shop(platform: platform, name: name, logo: logo, description: label, entryDescription: entry,
                    scores: scores)
    }
}

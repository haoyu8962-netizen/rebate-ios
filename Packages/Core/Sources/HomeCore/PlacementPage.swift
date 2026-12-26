import Foundation
import Router

/// CT-27 / BR-TEXT-28～30。只解析「我的」与搜索，不改变首页允许的类型与外链规则。
public enum PlacementSlot: String, Sendable, CaseIterable {
    case me, search

    public var id: String {
        self == .me ? "more_services" : "search_top"
    }

    public var page: String {
        self == .me ? "Me" : "Search"
    }
}

public struct PlacementItem: Sendable, Identifiable {
    public enum Badge: Equatable, Sendable { case dot, text(String) }

    public let id: Int
    public let title: String?
    public let image: String?
    public let digest: String?
    public let target: RouteTarget?
    public let adLabel: String?
    public let product: HomeProductUi?
    let end: Int64?
    let mark: HomeBadge?

    public func badge(at now: Int64) -> Badge? {
        guard let mark, mark.expireMillis.map({ $0 > now }) ?? true else { return nil }
        switch mark.kind {
        case .dot: return .dot
        case .text: return mark.text.map(Badge.text)
        case .none: return nil
        }
    }
}

public struct PlacementPage: Sendable {
    public enum Kind: String, Sendable {
        case services = "icon_grid"
        case banner
        case products = "product_scroll"
    }

    public let slot: PlacementSlot
    public let version: Int
    public let kind: Kind
    public private(set) var ratio = 0.4
    public private(set) var autoplayMillis = 0
    public private(set) var title: String?
    public private(set) var more: RouteTarget?
    public private(set) var items: [PlacementItem] = []
    public private(set) var problems = Set<String>()
    private var productLimit = 0
    private let end: Int64?
    private let label: String?

    public func active(at now: Int64) -> Bool {
        end.map { $0 > now } ?? true
    }

    public func visible(at now: Int64) -> [PlacementItem] {
        guard active(at: now) else { return [] }
        return items.filter { item in item.end.map { $0 > now } ?? true }
    }

    public func nextChange(after now: Int64) -> Int64? {
        guard active(at: now) else { return nil }
        let times = visible(at: now).flatMap { [$0.end, $0.mark?.expireMillis] }
        return (times + [end]).compactMap(\.self).filter { $0 > now }.min()
    }

    public static func decode(_ data: Data?, slot: PlacementSlot, version: String, now: Int64) -> PlacementPage? {
        guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["page_key"] as? String == slot.rawValue, let pageVersion = HomeValue.integer(json["version"]),
              pageVersion > 0, let sections = json["sections"] as? [[String: Any]], sections.count == 1,
              let section = sections.first, section["id"] as? String == slot.id,
              HomeValue.integer(section["version"]) == 1,
              let type = section["type"] as? String, let kind = Kind(rawValue: type),
              (kind == .services) == (slot == .me),
              let source = section["data_source"] as? [String: Any],
              let props = (section["props"] ?? [String: Any]()) as? [String: Any],
              HomeSectionFilter.keep(minAppVersionJsonOrNull: section["min_app_version"],
                                     absent: section["min_app_version"] == nil, platform: "ios", appVersion: version),
              let window = Window(section), window.contains(now) else { return nil }
        var page = PlacementPage(slot: slot, version: pageVersion, kind: kind, end: window.end,
                                 label: HomeValue.text(section["ad_label"]))
        guard page.read(source, props: props, now: now) else { return nil }
        return page
    }

    /// 路由检查由 App 使用本机实际路由表和当前来源名单注入，展示和点击各检查一次。
    public func allowing(_ valid: (RouteTarget) -> Bool) -> PlacementPage {
        var copy = self
        copy.items = items.filter { item in
            guard let target = item.target else { return kind == .banner }
            return valid(target)
        }
        if items.count != copy.items.count {
            copy.problems.insert("invalid_target")
        }
        if let more, !valid(more) {
            copy.more = nil
            copy.problems.insert("invalid_target")
        }
        return copy
    }

    @MainActor public func projectingProducts(
        _ apply: @MainActor ([String: JSONValue]) -> [String: JSONValue]?
    ) -> PlacementPage {
        guard kind == .products else { return self }
        var result = self
        result.items = items.compactMap { original in
            guard let value = original.product?.projecting(apply) else { return nil }
            return PlacementItem(id: original.id, title: original.title, image: original.image,
                                 digest: original.digest, target: original.target, adLabel: original.adLabel,
                                 product: value, end: original.end, mark: original.mark)
        }
        return result
    }

    @MainActor public func withProducts(_ data: Data?, now: Int64) -> PlacementPage? {
        guard kind == .products, active(at: now), let data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = json["items"] as? [Any] else { return nil }
        var page = self
        page.items = raw.prefix(productLimit).enumerated().compactMap { slot, value -> PlacementItem? in
            guard let parsed = HomeController.productItem(value), let product = parsed.product else { return nil }
            let fields = product.fields
            guard fields["availability"]?.stringValue != "off_shelf",
                  fields["rebate_basis"]?.stringValue != "no_rebate" else { return nil }
            return PlacementItem(id: slot, title: parsed.title, image: parsed.image, digest: nil, target: parsed.action,
                                 adLabel: parsed.adLabel ?? label, product: product, end: nil, mark: nil)
        }
        return page
    }
}

private extension PlacementPage {
    typealias Object = [String: Any]

    struct Window {
        let start: Int64?
        let end: Int64?

        init?(_ item: Object) {
            start = HomeEntryValue.instant(item["start_at"])
            end = HomeEntryValue.instant(item["end_at"])
            if item["start_at"] != nil, start == nil {
                return nil
            }
            if item["end_at"] != nil, end == nil {
                return nil
            }
            if let start, let end, start >= end {
                return nil
            }
        }

        func contains(_ now: Int64) -> Bool {
            (start.map { $0 <= now } ?? true) && (end.map { now < $0 } ?? true)
        }
    }

    mutating func readPool(_ source: Object, props: Object) -> Bool {
        guard source["kind"] as? String == "product_pool", HomeValue.text(source["pool_id"]) != nil,
              let limit = HomeValue.integer(source["limit"]),
              (1...Int(Int32.max)).contains(limit) else { return false }
        productLimit = limit
        title = HomeValue.text(props["title"]).flatMap { $0.unicodeScalars.count <= 20 ? $0 : nil }
        more = RouteTargetCheck.target(props["more_action"])
        if props["more_action"] != nil, more == nil {
            problems.insert("invalid_target")
        }
        return true
    }

    mutating func read(_ source: Object, props: Object, now: Int64) -> Bool {
        if kind == .products {
            return readPool(source, props: props)
        }
        guard source["kind"] as? String == "static", let list = source["items"] as? [Any] else { return false }
        if kind == .services {
            guard (1...12).contains(list.count), HomeValue.integer(props["columns"] ?? 4) == 4 else { return false }
        } else {
            guard let height = (props["height_ratio"] ?? 0.4) as? NSNumber, CFGetTypeID(height) != CFBooleanGetTypeID(),
                  height.doubleValue.isFinite, height.doubleValue > 0,
                  let interval = HomeValue.integer(props["autoplay_ms"] ?? 0),
                  (0...Int(Int32.max)).contains(interval) else { return false }
            ratio = min(1, max(0.2, height.doubleValue))
            autoplayMillis = interval
        }
        for (index, raw) in list.enumerated() {
            guard let item = raw as? Object, let window = Window(item) else {
                problems.insert("bad_type")
                continue
            }
            guard window.contains(now) else { continue }
            if let row = decodeItem(item, index: index, end: window.end) {
                items.append(row)
            } else {
                problems.insert("invalid_item")
            }
        }
        return true
    }

    func decodeItem(_ item: Object, index: Int, end: Int64?) -> PlacementItem? {
        let target = RouteTargetCheck.target(item["action"])
        if item["action"] != nil, target == nil {
            return nil
        }
        let badge = HomeEntryValue.badge(item["badge"])
        if item["badge"] != nil, kind != .services || badge == nil {
            return nil
        }
        if kind == .services {
            guard Set(item.keys).isSubset(of: ["icon", "action", "title", "badge", "start_at", "end_at"]),
                  let target, let title = HomeValue.text(item["title"]), title.unicodeScalars.count <= 6,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let asset = item["icon"] as? Object, Set(asset.keys) == ["url", "sha256"],
                  let digest = asset["sha256"] as? String, let raw = Self.image(asset["url"]),
                  HomeEntryValue.matchesAssetURL(raw), digest.count == 64,
                  URL(string: raw)?.deletingPathExtension().lastPathComponent == digest else { return nil }
            return PlacementItem(id: index, title: title, image: raw, digest: digest, target: target, adLabel: nil,
                                 product: nil, end: end, mark: badge)
        }
        guard let raw = Self.image(item["image"]) else { return nil }
        return PlacementItem(id: index, title: HomeValue.text(item["alt"]), image: raw, digest: nil, target: target,
                             adLabel: HomeValue.text(item["ad_label"]) ?? label, product: nil, end: end, mark: badge)
    }

    static func image(_ value: Any?) -> String? {
        guard let raw = HomeValue.https(value), raw.unicodeScalars.count <= 2048,
              let url = URL(string: raw), url.user == nil, url.password == nil else { return nil }
        return raw
    }
}

public extension HomeScopeKey {
    /// 与首页同一清理边界，但各页面使用独立文件，缓存不能跨页覆盖。
    func placement(_ slot: PlacementSlot) -> HomeScopeKey {
        HomeScopeKey(parts: ["placement", slot.rawValue] + parts)
    }
}

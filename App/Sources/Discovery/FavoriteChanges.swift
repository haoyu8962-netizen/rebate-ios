import CouliNetwork
import Foundation
import Generated

/// 收藏写入只允许传平台和商品标识。价格、口令、链接和商品标题都不进入请求。
struct FavoriteTarget: Hashable, Identifiable, Sendable {
    let platform: String
    let key: String

    var id: String {
        platform + ":" + key
    }

    init?(platform: String, key: String) {
        guard Platform.allCases.contains(where: { $0.rawValue == platform }),
              (3...128).contains(key.unicodeScalars.count), key.rangeOfCharacter(from: .controlCharacters) == nil
        else { return nil }
        self.platform = platform
        self.key = key
    }

    init?(card: [String: Any]) {
        guard let platform = card["platform"] as? String, let key = card["product_key"] as? String else { return nil }
        self.init(platform: platform, key: key)
    }

    var fields: [String: String] {
        ["platform": platform, "product_key": key]
    }

    func call(save: Bool, idempotencyKey: String) -> ApiCall {
        ApiCall(operationId: save ? "addFavorite" : "removeFavorite",
                pathParams: fields, idempotencyKey: idempotencyKey)
    }

    func matches(_ data: Data?) -> Bool {
        guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let date = obj["favorited_at"] as? String, !date.isEmpty else { return false }
        return FavoriteTarget(card: obj) == self
    }
}

extension DiscoveryFeed.Row {
    var target: FavoriteTarget? {
        FavoriteTarget(platform: platform, key: key)
    }

    /// D-32：查不到与无返利合并计数，不向展示层和分享选择器交付这些商品的内容。
    var unavailable: Bool {
        invalid || card["rebate_basis"] as? String == "no_rebate"
            || card["availability"] as? String == "off_shelf"
    }
}

struct FavoriteBatch: Equatable, Identifiable {
    static let limit = 100
    let id = UUID()
    let items: [FavoriteTarget]

    var call: ApiCall? {
        guard (1...Self.limit).contains(items.count),
              let body = try? JSONSerialization.data(
                  withJSONObject: ["items": items.map(\.fields)],
                  options: [.sortedKeys]
              ),
              let encoded = String(data: body, encoding: .utf8) else { return nil }
        return ApiCall(operationId: "batchDeleteFavorites", body: encoded, idempotencyKey: id.uuidString.lowercased())
    }

    static func plan(_ rows: [DiscoveryFeed.Row]) -> [Self] {
        var seen = Set<FavoriteTarget>()
        let targets = rows.compactMap(\.target).filter { seen.insert($0).inserted }
        return stride(from: 0, to: targets.count, by: limit).map { start in
            FavoriteBatch(items: Array(targets[start..<min(targets.count, start + limit)]))
        }
    }
}

/// 一次只确认当前已加载的集合。分页新增的商品不自动勾选，确认后也不进入同一次删除。
struct FavoriteSelection {
    enum Intent { case selected, unavailable }
    private(set) var managing = false
    private(set) var selected = Set<String>()
    private(set) var confirmation: [FavoriteBatch] = []
    private(set) var deleting: [FavoriteBatch] = []
    private var retry: [FavoriteBatch] = []

    var busy: Bool {
        !deleting.isEmpty
    }

    var count: Int {
        confirmation.reduce(0) { $0 + $1.items.count }
    }

    mutating func reconcile(_ visible: [DiscoveryFeed.Row]) {
        guard !busy, confirmation.isEmpty else { return }
        selected.formIntersection(visible.map(\.id))
    }

    mutating func toggleMode() {
        guard !busy else { return }
        managing.toggle()
        selected = []
        confirmation = []
    }

    mutating func toggle(_ row: DiscoveryFeed.Row) {
        guard managing, !busy, !row.unavailable, row.rank == nil else { return }
        if !selected.insert(row.id).inserted {
            selected.remove(row.id)
        }
    }

    func all(_ rows: [DiscoveryFeed.Row]) -> Bool {
        let eligible = rows.filter { $0.rank == nil && !$0.unavailable }
        return !eligible.isEmpty && eligible.allSatisfy { selected.contains($0.id) }
    }

    mutating func toggleAll(_ rows: [DiscoveryFeed.Row]) {
        guard managing, !busy else { return }
        selected = all(rows) ? [] : Set(rows.filter { $0.rank == nil && !$0.unavailable }.map(\.id))
    }

    mutating func ask(_ intent: Intent, in rows: [DiscoveryFeed.Row]) {
        guard !busy else { return }
        let requested = rows.filter { row in
            guard row.rank == nil else { return false }
            switch intent {
            case .unavailable: return row.unavailable
            case .selected: return managing && !row.unavailable && selected.contains(row.id)
            }
        }
        let plan = FavoriteBatch.plan(requested)
        confirmation = plan.map(\.items) == retry.map(\.items) ? retry : plan
    }

    mutating func cancel() {
        confirmation = []
    }

    mutating func confirm(_ plan: [FavoriteBatch]) {
        guard !busy, !plan.isEmpty, confirmation == plan else { return }
        deleting = plan
        retry = []
        confirmation = []
    }

    mutating func finish(_ batch: FavoriteBatch, success: Bool) {
        guard deleting.first == batch else { return }
        if success {
            selected.subtract(batch.items.map(\.id))
            deleting.removeFirst()
        } else {
            retry = deleting
            deleting = []
        }
    }
}

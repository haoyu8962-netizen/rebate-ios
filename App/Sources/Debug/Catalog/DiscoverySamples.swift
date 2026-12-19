#if DEBUG
import Foundation

/// UI-r3 对照用的当前报价。金额以分计，不读取 App 身份、浏览历史、剪贴板和服务端数据。
struct SampleQuote: Identifiable, Equatable {
    let id: String
    let title: String
    let symbol: String
    let platform: String
    var price: Int64
    let rebate: Int64
    var coupon: Int64
    var active = true
    var fresh = true
    var single = true
    var startingAt = false

    init(_ id: String, _ title: String, _ symbol: String, _ platform: String, _ price: Int64, _ rebate: Int64,
         coupon: Int64 = 0) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.platform = platform
        self.price = price
        self.rebate = rebate
        self.coupon = coupon
    }

    var valid: Bool {
        active && fresh && price > 0 && coupon >= 0
    }

    var card: [String: Any] {
        ["platform": platform, "title": title, "price_fen": price + coupon,
         "final_price_fen": price, "coupon_fen": coupon, "rebate_basis": "normal",
         "rebate_min_fen": rebate, "rebate_max_fen": rebate, "availability": "ok",
         "cta": ["text_key": "btn.buy.rebate"], "benefit_tags": coupon > 0 ? ["有券"] : [],
         "disclaimer_keys": ["price_basis"]]
    }
}

struct SampleGroup: Identifiable {
    let id: String
    let keys: [String]
    let description: String
    let ceiling: Int64?

    init(_ title: String, _ words: [String], _ description: String = "", ceiling: Int64? = nil) {
        id = title
        keys = words
        self.description = description
        self.ceiling = ceiling
    }

    /// 用最新报价重新关联商品。返利不抵扣清单预算，报价变化后数量、排序和展示读取相同结果。
    func rows(_ catalog: [SampleQuote], couponOnly: Bool = false, ascending: Bool = false) -> [SampleQuote] {
        var seen = Set<String>()
        let quotes = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { _, newest in newest })
        let items = keys.compactMap { id -> SampleQuote? in
            guard let item = quotes[id], item.valid, seen.insert(id).inserted,
                  !couponOnly || item.coupon > 0 else { return nil }
            if let ceiling, !item.single || item.startingAt || item.price > ceiling {
                return nil
            }
            return item
        }
        return ascending ? items.sorted { $0.price < $1.price } : items
    }
}

enum SampleCatalog {
    static let departments = [
        SampleGroup("超市百货", ["抽纸", "大米", "牛奶", "燕麦"]),
        SampleGroup("食品生鲜", ["牛奶", "大米", "燕麦", "砂糖橘", "坚果"]),
        SampleGroup("家居日用", ["抽纸", "马克杯", "浴巾", "保温杯", "收纳篮"]),
        SampleGroup("美妆个护", ["精华", "洁面", "护手霜"]),
        SampleGroup("数码家电", ["耳机", "音箱", "台灯"]),
        SampleGroup("母婴用品", ["玩偶", "儿童牛奶", "积木"]),
    ]

    static let topics = [
        SampleGroup("20 元以内", ["护手霜", "坚果", "燕麦", "保温杯"], "按单件展示价筛选，预估返利不抵扣付款。", ceiling: 2000),
        SampleGroup("通勤随身", ["保温杯", "耳机", "护手霜"], "装进通勤包的保温杯、耳机和护手霜。"),
        SampleGroup("居家焕新", ["台灯", "浴巾", "收纳篮", "马克杯"], "从一条新浴巾到床头暖灯，给家换个心情。"),
        SampleGroup("亲子时光", ["积木", "玩偶", "儿童牛奶"], "一起搭积木，给睡前故事选一只小熊。"),
        SampleGroup("早餐补给", ["燕麦", "坚果", "砂糖橘", "牛奶"], "用牛奶泡燕麦，加一把坚果和一份鲜果。"),
    ]

    /// 凑狸演示稿与本机组件目录样例，仅用系统符号。未接网络图片。
    static let products: [SampleQuote] = [
        .init("抽纸", "柔软抽纸 24 包", "shippingbox", "taobao", 1734, 56, coupon: 500),
        .init("大米", "东北长粒香大米 10 kg", "bag", "jd", 3990, 135),
        .init("牛奶", "全脂纯牛奶 250ml × 24 盒", "waterbottle", "taobao", 3990, 234, coupon: 500),
        .init("燕麦", "原味即食燕麦片 800g", "takeoutbag.and.cup.and.straw", "taobao", 1990, 110),
        .init("砂糖橘", "新鲜砂糖橘 2.5 kg", "leaf", "pdd", 2490, 68, coupon: 500),
        .init("坚果", "混合坚果 罐装 200g", "tree", "jd", 1890, 65, coupon: 300),
        .init("马克杯", "青瓷手绘花朵马克杯", "mug", "taobao", 2690, 160),
        .init("浴巾", "纯棉浴巾 两条装", "shower", "taobao", 3990, 165, coupon: 1000),
        .init("保温杯", "随行保温杯 480ml", "waterbottle", "taobao", 4500, 180),
        .init("收纳篮", "手编收纳篮 一对装", "basket", "taobao", 3200, 112),
        .init("精华", "山茶保湿精华 30ml × 3 支", "drop", "taobao", 8900, 450, coupon: 1000),
        .init("洁面", "山茶保湿洁面乳 120ml", "bubbles.and.sparkles", "taobao", 3600, 180),
        .init("护手霜", "花香护手霜 3 支装", "hand.raised", "taobao", 1990, 88, coupon: 500),
        .init("耳机", "蓝牙耳机 标准版 奶白色", "headphones", "jd", 8900, 270, coupon: 1000),
        .init("音箱", "复古蓝牙音箱 海盐绿", "hifispeaker", "jd", 8900, 356, coupon: 2000),
        .init("台灯", "蘑菇台灯 暖光 蜜橙色", "lamp.desk", "jd", 5800, 210, coupon: 1000),
        .init("玩偶", "小熊玩偶 轻柔安抚款", "pawprint", "taobao", 3600, 150),
        .init("儿童牛奶", "儿童牛奶 12 盒", "drop", "taobao", 2990, 95),
        .init("积木", "彩色木质积木 40 粒", "cube", "pdd", 3990, 123),
    ]

    enum Scenario: String, CaseIterable {
        case regular = "当前报价"
        case repriced = "券过期与变价"
        case none = "报价失效"

        var catalog: [SampleQuote] {
            products.map { item in
                var value = item
                switch self {
                case .regular: break
                case .repriced:
                    if value.id == "护手霜" {
                        value.price += value.coupon; value.coupon = 0
                    }
                    if value.id == "坚果" {
                        value.price = 2090; value.coupon = 0
                    }
                case .none: value.fresh = false
                }
                return value
            }
        }
    }

    static func search(_ keyword: String) -> [SampleQuote] {
        let text = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if let group = departments.first(where: { $0.id == text }) {
            return group.rows(products)
        }
        return products.filter { text.isEmpty || $0.title.contains(text) }
    }
}

/// 两套明确的本机样例，页面关闭即销毁。没有写入足迹的入口。
struct SampleShelf {
    enum Account: String, CaseIterable { case first = "样例甲", second = "样例乙" }
    enum Change: Equatable { case clearHistory, remove(Set<String>) }
    struct Confirmation: Identifiable {
        let id = UUID()
        let account: Account
        let change: Change
    }

    private var viewed: [Account: [String]] = [.first: ["坚果", "台灯", "护手霜"], .second: ["积木", "浴巾"]]
    private var saved: [Account: [String]] = [.first: ["台灯", "坚果", "燕麦", "抽纸"], .second: ["儿童牛奶", "音箱", "浴巾"]]
    private(set) var account = Account.first
    private(set) var selected = Set<String>()
    private(set) var editing = false
    private(set) var pending: Confirmation?
    var history: [String] {
        viewed[account] ?? []
    }

    var favorites: [String] {
        saved[account] ?? []
    }

    var invalid: Set<String> {
        Set(favorites).intersection(["抽纸", "音箱"])
    }

    mutating func use(_ id: Account) {
        account = id
        manage(false)
    }

    mutating func manage(_ value: Bool) {
        editing = value
        selected.removeAll()
        pending = nil
    }

    mutating func toggle(_ id: String) {
        guard favorites.contains(id), editing else { return }
        if !selected.insert(id).inserted {
            selected.remove(id)
        }
    }

    mutating func selectAll() {
        guard editing else { return }
        selected = selected.count == favorites.count ? [] : Set(favorites)
    }

    mutating func ask(_ change: Change) {
        switch change {
        case .clearHistory: guard !history.isEmpty else { return }
        case let .remove(ids): guard !ids.isEmpty, ids.isSubset(of: favorites) else { return }
        }
        pending = Confirmation(account: account, change: change)
    }

    mutating func cancel() {
        pending = nil
    }

    mutating func confirm(_ confirmation: Confirmation) {
        guard pending?.id == confirmation.id, confirmation.account == account else { return }
        switch confirmation.change {
        case .clearHistory: viewed[account] = []
        case let .remove(ids):
            saved[account] = favorites.filter { !ids.contains($0) }
            manage(false)
        }
        pending = nil
    }
}
#endif

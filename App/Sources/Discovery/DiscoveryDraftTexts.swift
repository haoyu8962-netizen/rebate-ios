import Foundation
import Generated

// 待定稿，不得提审：热销榜与收藏夹入口（UI-r3 batch4 discovery）里契约 texts.default.json 还没有的文案键，照交付稿逐字集中放在这一处
// （同 SearchDraftTexts、ClipboardDraftTexts 的草稿表写法；规划仓库 needs.md 待补登记编号）。
// 契约已有的键（state.retry）一律读 DefaultTexts，不放这里。契约补键后删除草稿、改读 DefaultTexts；提审前（QA-07）必须替换。

/// 热销榜 / 收藏夹草稿文字（集中一处）。待定稿，不得提审。
enum DiscoveryTexts {
    /// 待定稿，不得提审。键 → 草稿文字。
    static let drafts: [String: String] = [
        "discovery.rank.title": "平台热销榜",
        "discovery.saved.title": "我的收藏",
        "favorites.unavailable.notice": "有 {count} 件收藏的商品暂时看不到",
        "favorites.delete_confirm.title": "从收藏夹删除选中的 {n} 件商品？",
        "favorites.cancel": "取消",
        "favorites.delete_partial": "部分商品未能删除，请重试",
        "favorites.delete_failed": "删除未确认，请重试",
        "favorite.failed": "收藏状态暂未更新，请重试",
        "favorites.share": "分享赚",
        "discovery.filter.all": "全部",
        "discovery.list.more": "加载更多",
        "discovery.rank.empty": "暂无上榜商品",
        "rank.empty.title": "这个类目暂无榜单数据",
        "rank.empty.desc": "换个类目或平台看看",
        "rank.empty.all_categories": "看全部类目",
        "discovery.load_failed": "暂时加载失败",
        "discovery.rank.absent": "当前平台暂无可用榜单",
        "discovery.similar": "找相似",
        "discovery.rate_limited": "请求频繁，请稍后重试",
        "discovery.reload": "重新加载",
        "discovery.list.no_more": "已加载全部",
    ]

    /// 先取契约字典，再取草稿；缺键返回空串。
    static func text(_ key: String) -> String {
        DefaultTexts.text(key) ?? drafts[key] ?? ""
    }

    static var rank: String {
        text("discovery.rank.title")
    }

    static var saved: String {
        text("discovery.saved.title")
    }

    static var all: String {
        text("discovery.filter.all")
    }

    static var more: String {
        text("discovery.list.more")
    }

    static var retry: String {
        text("state.retry")
    }

    static var empty: String {
        text("discovery.rank.empty")
    }

    static var error: String {
        text("discovery.load_failed")
    }

    static var absent: String {
        text("discovery.rank.absent")
    }

    static var similar: String {
        text("discovery.similar")
    }

    static var retryLater: String {
        text("discovery.rate_limited")
    }

    static var reload: String {
        text("discovery.reload")
    }

    static var refreshed: String {
        text("discovery.list.no_more")
    }
}

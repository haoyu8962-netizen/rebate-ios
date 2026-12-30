import OrderCore

/// 订单页的文案：第 4 批新稿（我的订单、订单详情）用到、契约字典与 OrderDraftTexts 都还没有的键放这里，其余照旧交给 OrderDraftTexts。
/// 页面取这些键取不到（空串）时会退回原来的键，所以只用 OrderDraftTexts 的测试宿主照样有字。
/// TODO(N-31) 待定稿，不得提审：契约补键后删掉本表、改读字典。
struct AppOrderTexts: OrderTexts {
    private let base = OrderDraftTexts()

    static let drafts: [String: String] = [
        "order_list.page_title": "我的订单",
        "order_list.tab.self_orders": "自购订单",
        "order_list.tab.share_orders": "分享订单",
        "order_list.filter.all_status": "全部状态",
        "order_list.filter.clear": "清除筛选",
        "order_list.filter.summary": "{n} 笔订单 · 按付款时间",
        "order_list.empty_filtered": "没有符合条件的订单",
        "order_list.search.clear_action": "清除搜索",
        "order_list.tail": "尾号 {tail}",
        "order_list.paid_at": "{time} 付款",
        "order_detail.status_caption": "订单状态",
        "order_detail.updated_at": "更新于 {time}",
        "order_detail.progress": "订单进度",
        "order_detail.ask_ai_order": "问 AI 这笔订单",
        "order_detail.wallet_entry": "查看余额与提现",
    ]

    func text(_ key: String) -> String {
        Self.drafts[key] ?? base.text(key)
    }

    /// 本表的键：填上变量；有变量没填上（值缺失或为空）时返回空串，由页面退回原来的写法。
    func format(_ key: String, _ vars: [String: String]) -> String {
        guard var out = Self.drafts[key] else { return base.format(key, vars) }
        for (name, value) in vars where !value.isEmpty {
            out = out.replacingOccurrences(of: "{\(name)}", with: value)
        }
        return out.contains("{") ? "" : out
    }
}

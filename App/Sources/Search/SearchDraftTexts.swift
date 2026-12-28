import Foundation
import Generated
import ProductSearch

// TODO(N-27) 待定稿，不得提审：搜索页与商品详情页里契约 texts.default.json 还没有的文案键（APP-06a rule-gaps：
// btn.buy*、口径说明句、普通搜索空态键、平台名、排序名等未入契约）。照设计稿 Search、SearchTyping、SearchEmpty、
// SearchFilterPrice、SearchDisclaimerNote、Product、A11yHitSearch、A11yFocusProduct 逐字集中放在这一处；排序名照 BR-PRICE-18，
// 口径说明句照 BR-PRICE-17 默认文案（与 DS-01 组件目录同一句）。三端同名（iOS / Android / 鸿蒙 SearchDraftTexts）。
// 有键的（error.*、external_page.retry）一律读 DefaultTexts，不放这里。
// 整张表都是「待定稿，不得提审」：契约补键后删除本文件、改读 DefaultTexts；提审前（QA-07）必须替换。
// 只允许 App 外壳引用；Feature 目录不得出现中文。

/// 搜索 / 详情草稿文字（集中一处）。TODO(N-27) 待定稿，不得提审。
enum SearchDraftTexts {
    /// TODO(N-27) 待定稿，不得提审。键 → 草稿文字。
    static let drafts: [String: String] = [
        "search.layout.grid": "切换到双列",
        "search.layout.list": "切换到单列",
        // 平台名（contracts/enums/platform 的显示名未入契约字典）
        "platform.taobao": "淘宝",
        "platform.jd": "京东",
        "platform.pdd": "拼多多",
        "platform.meituan": "美团",
        "platform.vip": "唯品会",
        "platform.douyin": "抖音",
        "platform.eleme": "饿了么",
        "platform.kuaishou": "快手",
        "platform.suning": "苏宁",
        // 购买按钮动词（ProductCta.text_key，BR-TEXT-12；契约字典缺键）
        "btn.buy": "去购买",
        "btn.buy.coupon": "领券购买",
        "btn.buy.no_rebate": "去购买（无返利）",
        // 口径说明（BR-PRICE-03 / 17 默认文案；disclaimer_keys）
        "price_basis": "券后价按单件计算，不含运费及会员价等优惠，以下单页为准",
        "price_basis.general": "价格按单件计算，不含运费及会员价等优惠，以下单页为准",
        "rebate_estimate": "预估返利以平台结算为准，未结算或订单失效时不返",
        "rebate_compare": "以结算为准",
        // 卡片
        "card.disclaimer_button": "价格与返利说明",
        "card.disclaimer_title": "价格与返利说明",
        "card.disclaimer_close": "知道了",
        // 价格不可用（BR-PRICE-01、AC-S1-09）与按钮「稍后再试」（BR-TEXT-14 正文）
        "card.price_unavailable": "暂时查不到该商品价格",
        "card.retry_later": "稍后再试",
        // 错误正文后的追踪编号（03 §4.2；文案键没有 {trace6} 占位时补在正文后，共性 12）
        "error.trace_suffix": "（{trace6}）",
        // 详情页入账说明（BR-TEXT-04、F-PROD-05；设计稿 Product 口径说明框第二行，共性 15）
        "product.settle_note": "确认收货后随联盟月度结算入账",
        // 取价处的降级提示（BR-PRICE-11）
        "card.price_stale": "价格可能已变化，以下单页为准",
        // Search / SearchTyping
        "search.back": "返回",
        "search.hot_words.title": "热门搜索",
        "search.placeholder": "搜索商品",
        "search.clear": "清除",
        "search.submit": "搜索",
        "search.tabs": "平台",
        "search.history.title": "搜索历史",
        "search.history.clear": "清空",
        "search.history.clear_confirm.title": "清空搜索历史？",
        "search.history.clear_confirm.desc": "清空后不能恢复",
        "common.cancel": "取消",
        "search.sort.default": "综合排序",
        "search.sort.sales_desc": "销量",
        "search.sort.final_price_asc": "券后价从低到高",
        "search.sort.rebate_desc": "返利从高到低",
        // SearchFilterPrice
        "search.filter.coupon": "只看有券",
        "search.filter.price": "价格",
        "search.filter.price_range": "券后 {min}–{max}",
        "search.filter.price_summary": "券后 {range}",
        "search.price.at_least": "{min} 以上",
        "search.price.at_most": "{max} 以下",
        "search.price.min_label": "价格下限",
        "search.price.max_label": "价格上限",
        "search.price.note": "按券后价筛选，单位元。只填一边也可以。关闭不保存本次改动",
        "search.price.preset.under_20": "20 以下",
        "search.price.preset.20_50": "20–50",
        "search.price.preset.50_100": "50–100",
        "search.price.preset.over_100": "100 以上",
        "search.price.error.min_gt_max": "价格下限不能高于价格上限",
        "search.price.error.out_of_range": "请输入 0.01 到 100000 之间的金额",
        "search.filter.sheet.reset": "重置",
        "search.filter.sheet.confirm": "确定",
        "search.filter.sheet.close": "关闭",
        "search.price.keyboard_done": "完成",
        // SearchEmpty
        "search.empty.title": "没有找到相关商品",
        "search.empty.desc": "换个关键词，或换个平台试试",
        "search.empty_filtered.title": "没有找到符合条件的商品",
        "filter.current": "当前筛选：{conditions}",
        "filter.clear": "清除筛选条件",
        "search.recommend.title": "看看{platform_name}的其他商品",
        "search.recommend.note": "{platform_name}推荐商品，不受当前关键词和筛选条件限制",
        // 没有可搜索的平台（BR-PROD-10；设计稿无此画板）
        "search.unavailable.title": "暂时没有可以搜索的平台",
        // 分页（设计稿无文字，按 GUIDE §3 列表底部写法）
        "search.load_more": "加载更多",
        "search.loading": "加载中",
        "list.no_more": "没有更多了",
        // 缓存降级（BR-PROD-07 降级表「结果顶部显示」）
        "search.stale_notice": "价格可能已变化，下单前以平台为准",
        // Product / A11yFocusProduct
        // BR-TEXT-13 的固定摘要。这里只填首条日期、详情报价、图内曾记录的价。
        "price_trend.summary": "自 {start_date} 以来我们记录到的价格：当前 {current}，曾为 {low}",
        "price_trend.expanded": "已展开",
        "price_trend.collapsed": "已收起",
        "price_trend.select": "点选查看当天的价格",
        "price_trend.select.a11y": "上下轻扫，逐日查看有记录的价格",
        "feedback.updated": "商品报价已更新至 {price}，请核对后再提交",
        "feedback.refresh": "重新获取报价",
        "feedback.close": "关闭",
        "product.title": "商品详情",
        // BR-TEXT-14 表 C，D-26 的时间与两种失效原因。标题取 LinkLandingOwner-v2。
        "link_landing.title": "商品",
        "link_landing.install": "请先安装{platform_name}",
        "link_landing.copied": "链接已复制",
        "link_landing.quoted_at": "这是 {time} 的价格，点购买时会重新核对",
        "link_landing.invalid_reason.not_found": "没有找到这条链接对应的商品",
        "link_landing.invalid_reason.sharer_auth_invalid": "分享者的链接已不能使用，请联系分享者重新分享",
        "product.back": "返回",
        "product.ask_ai": "问问 AI",
        "product.image": "商品图片，{title}",
        "product.gallery.open": "查看大图",
        "coupon.detail.title": "优惠明细",
        "coupon.detail.pre_coupon": "券前价",
        "coupon.detail.pre_coupon.pdd": "拼单券前价",
        "coupon.detail.coupon": "优惠券",
        "coupon.detail.final": "券后价",
        "coupon.detail.final.pdd": "拼单券后价",
        "coupon.detail.verify": "在{platform_name}领券后，结算时核对抵扣金额。",
        "coupon.detail.verify.pdd": "选择拼单购买，结算时核对券是否抵扣。",
        "coupon.detail.until": "有效期至 {end_at}",
        "image.name.main": "商品主图",
        "image.name.other_n": "商品图 {n}",
        "image.load_failed": "图片加载失败",
        "image.tap_retry": "点一下重试",
        "product.research": "重新搜索",
        // 底栏组合胶囊左段【分享赚】（商品详情 v3，APP-13s；只在本构建能打开 ProductShare 时出现）
        "product.share": "分享赚",
        // 购买意图（只在 Debug / Staging 冒烟时提示；TODO(APP-06b) 换成 open 流程）
        "product.buy_intent.debug": "已发出购买意图（APP-06b 接 open 流程）",
    ]
}

/// 文案来源：契约字典 → 草稿表 → 契约 fallback；缺键返回空串。
struct AppSearchTexts: SearchTexts {
    func text(_ key: String) -> String {
        if key == "clipboard.search_by_name" {
            return ClipboardDraftTexts.drafts[key] ?? ""
        }
        return DefaultTexts.text(key) ?? SearchDraftTexts.drafts[key] ?? TradeDraftTexts.drafts[key] ?? DefaultTexts
            .fallback(key) ?? ""
    }

    func format(_ key: String, _ vars: [String: String]) -> String {
        var result = DefaultTexts.text(key) ?? SearchDraftTexts.drafts[key] ?? TradeDraftTexts.drafts[key] ?? ""
        for (name, value) in vars where !value.isEmpty {
            result = result.replacingOccurrences(of: "{\(name)}", with: value)
        }
        guard result.range(of: "\\{[a-z0-9_]+\\}", options: .regularExpression) != nil else {
            return result
        }
        return DefaultTexts.fallback(key)
            ?? result.replacingOccurrences(of: "\\{[a-z0-9_]+\\}", with: "", options: .regularExpression)
    }
}

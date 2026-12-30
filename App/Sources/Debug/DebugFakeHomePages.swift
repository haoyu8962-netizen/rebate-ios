#if DEBUG
// 本机演示数据；与测试 golden 分开，Release 不携带。
enum DebugFakeHomePages {
    static let json = #"""
    { "rank_entry": { "page_key": "home", "version": 103, "sections": [
      { "id": "entry", "type": "activity_entry", "version": 1, "props": {}, "data_source": {
        "kind": "static", "items": [
          { "title": "热销榜", "action": { "route": "HotRankList", "params": { "platform": "taobao" } } },
          { "title": "帮助", "action": { "route": "Help" } } ] } } ] },
      "default_home": { "page_key": "home", "version": 1, "sections": [ { "id": "default_icons",
    "type": "icon_grid", "version": 1, "props": { "columns": 5, "rows": 2 }, "data_source": {
    "kind": "static", "items": [ { "icon": "builtin:platform.taobao", "title": "淘宝", "action": {
    "route": "Search", "params": { "platform": "taobao" } } }, { "icon": "builtin:platform.jd",
    "title": "京东", "action": { "route": "Search", "params": { "platform": "jd" } } }, {
    "icon": "builtin:platform.pdd", "title": "拼多多", "action": { "route": "Search", "params": {
    "platform": "pdd" } } }, { "icon": "builtin:category.supermarket", "title": "超市百货", "action": {
    "route": "Search", "params": { "q": "超市百货" } } }, { "icon": "builtin:category.fresh",
    "title": "食品生鲜", "action": { "route": "Search", "params": { "q": "食品生鲜" } } }, {
    "icon": "builtin:category.baby", "title": "母婴用品", "action": { "route": "Search", "params": {
    "q": "母婴用品" } } }, { "icon": "builtin:category.beauty", "title": "美妆个护", "action": {
    "route": "Search", "params": { "q": "美妆个护" } } }, { "icon": "builtin:category.household",
    "title": "家居日用", "action": { "route": "Search", "params": { "q": "家居日用" } } }, {
    "icon": "builtin:category.electronics", "title": "数码家电", "action": { "route": "Search", "params": {
    "q": "数码家电" } } }, { "icon": "builtin:guide", "title": "新人指南", "action": { "route": "Help" } } ] }
    }, { "id": "default_activities", "type": "activity_entry", "version": 1, "props": {},
    "data_source": { "kind": "static", "items": [ { "title": "新人怎么拿返利", "action": { "route": "Help" } },
    { "title": "订单没显示怎么办", "action": { "route": "FindOrder" } } ] } } ] }, "banner": {
    "page_key": "home", "version": 2, "sections": [ { "id": "banner", "type": "banner", "version": 1,
    "ad_label": "推广", "props": { "height_ratio": 0.4, "autoplay_ms": 4000 }, "data_source": {
    "kind": "static", "items": [ { "image": "https://img.example.invalid/p/home-banner-a.png",
    "alt": "测试活动甲", "action": { "route": "Search", "params": { "q": "纸巾" } } }, {
    "image": "https://img.example.invalid/p/home-banner-b.png", "alt": "测试活动乙", "action": {
    "route": "ExternalPage", "params": { "url": "https://x.example.com/a?b=1", "title": "品牌活动说明",
    "nav_style": "dark" } } } ] } } ] }, "icon_grid": { "page_key": "home", "version": 3, "sections": [
    { "id": "icons", "type": "icon_grid", "version": 1, "props": { "columns": 4, "rows": 1 },
    "data_source": { "kind": "static", "items": [ {
    "icon": "https://img.example.invalid/p/home-icon-a.png", "title": "测试入口甲",
    "badge": { "kind": "text", "text": "测试" }, "action": { "route": "Search", "params": { "q": "测试入口甲" } } }, {
    "icon": "https://img.example.invalid/p/home-icon-b.png", "title": "新人指南", "action": {
    "route": "Help" } } ] } } ] }, "product_scroll": { "page_key": "home", "version": 4, "sections": [ {
    "id": "scroll", "type": "product_scroll", "version": 1, "props": { "title": "今日精选", "more_action": {
    "route": "Search", "params": { "q": "纸巾" } } }, "data_source": { "kind": "product_pool",
    "pool_id": "test_pool_scroll", "limit": 20 } } ] }, "product_grid": { "page_key": "home",
    "version": 5, "sections": [ { "id": "grid", "type": "product_grid", "version": 1, "props": {
    "columns": 2, "title": "超市百货" }, "data_source": { "kind": "product_pool",
    "pool_id": "test_pool_grid", "limit": 20 } } ] }, "activity_entry": { "page_key": "home",
    "version": 6, "sections": [ { "id": "activities", "type": "activity_entry", "version": 1,
    "props": {}, "data_source": { "kind": "static", "items": [ { "title": "新人怎么拿返利", "subtitle": "三步看懂",
    "action": { "route": "Help" } }, { "title": "订单没显示怎么办", "subtitle": "填订单号找回", "action": {
    "route": "FindOrder" } } ] } } ] }, "notice_static": { "page_key": "home", "version": 7,
    "sections": [ { "id": "notice_static", "type": "notice_bar", "version": 1, "props": {
    "mode": "static", "items": [ { "item_id": "notice_main", "content_version": 1,
    "text": "确认收货后，返利随联盟月度结算入账", "target": { "route": "Notice", "params": {
    "article_id": "test_notice_main" } }, "closable": true, "start_at": "2026-10-01T00:00:00+08:00",
    "end_at": null } ] }, "data_source": { "kind": "static" } } ] }, "notice_api": { "page_key": "home",
    "version": 8, "sections": [ { "id": "notice_api", "type": "notice_bar", "version": 1, "props": {
    "mode": "scroll" }, "data_source": { "kind": "api" } } ] }, "feed_infinite": { "page_key": "home",
    "version": 9, "sections": [ { "id": "feed", "type": "feed_infinite", "version": 1, "data_source": {
    "kind": "union_material", "platforms": [ "taobao", "jd", "pdd" ], "mix": "interleave" } } ] },
    "popup": { "page_key": "home", "version": 10, "sections": [ { "id": "popup", "type": "popup",
    "version": 1, "props": { "image": "https://img.example.invalid/p/home-popup.png", "daily_max": 1,
    "time_window": [ "09:00", "22:00" ] }, "data_source": { "kind": "static", "items": [ { "action": {
    "route": "AuthSheet", "params": { "platform": "taobao" } } } ] } } ] }, "long_text": {
    "page_key": "home", "version": 11, "sections": [ { "id": "long_title", "type": "activity_entry",
    "version": 1, "props": {}, "data_source": { "kind": "static", "items": [ {
    "title": "测试超长标题：这是专门用于检查首页在窄屏和大字号下换行显示的测试文字，请继续阅读直到这一段测试标题结束", "action": { "route": "Help" } } ] }
    }, { "id": "long_notice", "type": "notice_bar", "version": 1, "props": { "items": [ {
    "item_id": "long", "content_version": 1,
    "text": "测试超长公告：这是专门用于检查首页公告文字在窄屏和大字号下显示的测试内容，公告关闭按钮应保持可见，文字长度不会改变公告条目的解码结果。", "target": null,
    "closable": true, "start_at": "2026-10-01T00:00:00+08:00", "end_at": null } ] }, "data_source": {
    "kind": "static" } } ] }, "empty_source": { "page_key": "home", "version": 12, "sections": [ {
    "id": "empty_banner", "type": "banner", "version": 1, "props": { "height_ratio": 0.4,
    "autoplay_ms": 0 }, "data_source": { "kind": "static", "items": [] } }, { "id": "empty_icons",
    "type": "icon_grid", "version": 1, "props": { "columns": 5 }, "data_source": { "kind": "static",
    "items": [] } }, { "id": "empty_notice", "type": "notice_bar", "version": 1, "props": { "items": []
    }, "data_source": { "kind": "static" } } ] }, "mixed_bad": { "page_key": "home", "version": 13,
    "sections": [ { "id": "good_a", "type": "banner", "version": 1, "props": { "height_ratio": 0.4,
    "autoplay_ms": 0 }, "data_source": { "kind": "static", "items": [ {
    "image": "https://img.example.invalid/p/home-good-a.png", "action": { "route": "Help" } } ] } }, {
    "id": "unknown", "type": "future_card", "version": 1 }, { "id": "missing_version", "type": "banner",
    "props": { "height_ratio": 0.4, "autoplay_ms": 0 }, "data_source": { "kind": "static", "items": [] }
    }, { "id": "v2", "type": "banner", "version": 2, "props": { "height_ratio": 0.4, "autoplay_ms": 0 },
    "data_source": { "kind": "static", "items": [] } }, { "id": "missing_props", "type": "banner",
    "version": 1, "data_source": { "kind": "static", "items": [] } }, { "id": "bad_action",
    "type": "product_scroll", "version": 1, "props": { "title": "测试坏动作", "more_action": {
    "js": "test_only" } }, "data_source": { "kind": "product_pool", "pool_id": "test_bad_action",
    "limit": 20 } }, { "id": "good_a", "type": "banner", "version": 1, "props": { "height_ratio": 0.4,
    "autoplay_ms": 0 }, "data_source": { "kind": "static", "items": [] } }, { "id": "bad_item",
    "type": "banner", "version": 1, "props": { "height_ratio": 0.4, "autoplay_ms": 0 }, "data_source": {
    "kind": "static", "items": [ { "action": { "route": "Help" } } ] } }, { "id": "good_b",
    "type": "activity_entry", "version": 1, "props": {}, "data_source": { "kind": "static", "items": [ {
    "title": "测试正常入口", "action": { "route": "Help" } } ] } } ] }, "min_app_version": {
    "page_key": "home", "version": 14, "sections": [ { "id": "lower", "type": "banner", "version": 1,
    "min_app_version": { "ios": "1.2.0", "android": "1.2.0", "harmony": "1.2.0" }, "props": {
    "height_ratio": 0.4, "autoplay_ms": 0 }, "data_source": { "kind": "static", "items": [ {
    "image": "https://img.example.invalid/p/home-lower.png", "action": { "route": "Help" } } ] } }, {
    "id": "equal", "type": "banner", "version": 1, "min_app_version": { "ios": "1.10.0",
    "android": "1.10.0", "harmony": "1.10.0" }, "props": { "height_ratio": 0.4, "autoplay_ms": 0 },
    "data_source": { "kind": "static", "items": [ {
    "image": "https://img.example.invalid/p/home-equal.png", "action": { "route": "Help" } } ] } }, {
    "id": "higher", "type": "banner", "version": 1, "min_app_version": { "ios": "1.11.0",
    "android": "1.11.0", "harmony": "1.11.0" }, "props": { "height_ratio": 0.4, "autoplay_ms": 0 },
    "data_source": { "kind": "static", "items": [ {
    "image": "https://img.example.invalid/p/home-higher.png", "action": { "route": "Help" } } ] } } ] },
    "with_condition": { "page_key": "home", "version": 15, "sections": [ { "id": "condition_facts",
    "type": "banner", "version": 1, "condition": { "login": "yes", "has_parent": "no",
    "union_authorized": "no", "has_order": "yes" }, "props": { "height_ratio": 0.4, "autoplay_ms": 0 },
    "data_source": { "kind": "static", "items": [] } }, { "id": "condition_false", "type": "banner",
    "version": 1, "condition": false, "props": { "height_ratio": 0.4, "autoplay_ms": 0 },
    "data_source": { "kind": "static", "items": [] } }, { "id": "condition_text", "type": "banner",
    "version": 1, "condition": "test_not_an_expression", "props": { "height_ratio": 0.4,
    "autoplay_ms": 0 }, "data_source": { "kind": "static", "items": [] } }, { "id": "condition_array",
    "type": "banner", "version": 1, "condition": [ 1, false ], "props": { "height_ratio": 0.4,
    "autoplay_ms": 0 }, "data_source": { "kind": "static", "items": [] } }, { "id": "condition_null",
    "type": "banner", "version": 1, "condition": null, "props": { "height_ratio": 0.4, "autoplay_ms": 0
    }, "data_source": { "kind": "static", "items": [] } } ] } }
    """#
}
#endif

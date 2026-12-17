import Foundation

/// TODO(N-35): 集中草稿表；通用图名、公告关闭、错误页文案代拟，正式契约补齐后删除草稿项。
public enum HomeTextDrafts {
    public static let values = [
        "home.order.help": "订单帮助",
        "home.rail.title": "购物，先查返利",
        "home.rail.lead": "购物，", "home.rail.action": "先查返利",
        "home.search.placeholder": "搜商品名或粘贴链接",
        "home.deck.lookup": "这件能返多少？",
        "home.deck.lookup.hint": "复制商品链接或口令来查",
        "home.deck.search": "还没选好商品？",
        "home.deck.search.hint": "搜商品名，看看有哪些优惠",
        "home.deck.search.action": "搜商品",
        "home.deck.page": "第 {index} 张，共 {count} 张",
        "home.deck.switch": "切换互动卡片",
        "home.rebate": "我的返利",
        "home.orders": "我的订单",
        "home.orders.hint": "查看同步和结算进度",
        "home.rail.guide": "新手指南",
        "home.rail.lookup": "查商品返利",
        "home.rail.search": "在凑狸搜{platform}商品",
        "home.rail.close": "关闭教程",
        "home.rail.steps": "怎样下单能拿到返利",
        "home.rail.taobao.copy": "打开淘宝或天猫的商品详情，点分享，复制商品链接。",
        "home.rail.taobao.buy": "核对店铺、规格和可用券。需要淘宝授权时，按提示完成授权，再从凑狸进入淘宝下单。",
        "home.rail.jd.copy": "在京东选好商品和规格，点分享，复制商品链接。",
        "home.rail.jd.buy": "核对型号、店铺和预估返利。使用京东 PLUS 会员价时，注意商品页的返利提示。",
        "home.rail.pdd.copy": "在拼多多选择要买的商品，从商品详情分享并复制链接。",
        "home.rail.pdd.buy": "核对拼单价和返利提示。如出现比价提醒，先查看原因，再决定是否继续下单。",
        "home.rail.check": "回到凑狸点“查商品返利”，粘贴链接后查询，点商品查看详情。",
        "home.rail.track": "从凑狸商品详情进入平台完成购买。付款后回到“订单”查看同步和结算进度。",
        "platform.taobao": "淘宝", "platform.jd": "京东", "platform.pdd": "拼多多",
        "card.disclaimer_button": "查看口径说明", "card.price_unavailable": "暂时查不到该商品价格",
        "card.retry_later": "稍后再试",
        "home.image.entry": "活动图片", "home.notice.close": "关闭公告", "home.popup.name": "首页弹窗",
        "home.popup.close": "关闭", "home.more": "更多",
        // FU-IOS-A11Y-11：「更多」读屏名带区段标题（代拟，三端同名）
        "home.more_spoken": "{title} 更多", "home.retry": "重试", "home.load_failed": "加载失败",
        "home.loading": "正在加载", "home.finished": "已经到底了", "home.popup.image": "活动图片",
        // APP-11v（G-V09 / BR-TEXT-14 表 C，CT-16f 待补键）：首页搜索入口占位、【问 AI】、游客价值卡
        "search.placeholder": "搜商品名，或粘贴商品链接", "home.search.ask_ai": "问 AI",
        "home.guest_value.desc": "下单前先在凑狸查返利", "home.guest_value.login": "登录领返利",
    ]
}

import Foundation
import Generated
import ProductSearch

// TODO(N-27) 待定稿，不得提审：分享商品页（ProductShare-v2 / Edit / Edited / EditOverwriteConfirm / Converting / Unavailable）里
// 契约 texts.default.json 还没有的文案键，照画板逐字集中放在这一处（三端同名；详情【分享赚】的 product.share 在 SearchDraftTexts）。
// 契约已有的 share.*、price_basis*、platform.tag.*、error.* 一律读 DefaultTexts，不放这里。只允许 App 外壳引用；Feature 目录不得出现中文。

/// 分享页草稿文字（集中一处）。TODO(N-27) 待定稿，不得提审。
enum ShareDraftTexts {
    static let drafts: [String: String] = [
        // 页面与生成（ProductShareConverting-v2、ProductShareUnavailable-v2）
        "hub.backfill": "补填邀请码",
        "hub.bind": "确认绑定",
        "hub.ineligible": "当前账号不符合补填条件",
        "hub.title": "分享赚",
        "hub.subtitle": "生成推广链接",
        "hub.inviteUnavailable": "暂不可邀请",
        "hub.invite": "邀请好友",
        "hub.code": "分享邀请码",
        "hub.earnings": "收益看板",
        "hub.orders": "分享订单",
        "hub.search": "搜索商品",
        "hub.banner": "分享好物，赚推广收益",
        "hub.summary": "好友通过你的分享链接下单，你有机会获得推广收益。好友本人不获得返利。",
        "hub.rules": "分享规则",
        "hub.steps": "识别商品后点「去分享」，使用新生成的专属链接或口令。分享前需满 18 周岁，绑定手机并完成平台授权。",
        "hub.settle": "分享文案和海报不会显示你的收益。下单后等平台同步，可在分享订单里跟进。退款或失效可能影响收益，以平台结算为准。",
        "hub.source": "粘贴链接或口令",
        "hub.paste_hint": "粘贴商品链接或口令，多条可分行输入",
        "hub.favorite_hint": "选择商品后再生成推广链接",
        "hub.parse": "识别商品",
        "hub.retry": "重新识别",
        "hub.pick": "去分享",
        "hub.unavailable": "该商品暂时无法分享，试试其他商品",
        "hub.disabled": "暂时无法生成分享链接",
        "hub.favorites": "从收藏夹选",
        "hub.filter": "按标题查找已加载的收藏",
        "hub.no_match": "当前列表没有匹配的收藏",
        "hub.selected": "已选商品",
        "hub.generate": "生成分享链接",
        "hub.expired": "商品信息已变化，请重新加载后再选",
        "hub.preview": "好友看到的内容",
        "hub.preview.up": "前移",
        "hub.preview.down": "后移",
        "hub.session": "登录状态已变化，请返回重试",
        "share.title": "分享商品",
        "share.generating": "正在生成你的分享链接",
        "share.cancel": "取消",
        "share.ok": "知道了",
        "share.confirm": "确定",
        "share.auth_required": "分享前需完成{platform_name}授权",
        "share.go_auth": "去授权",
        // 预估推广收益提示条
        "share.est_promo.note": "以平台结算为准",
        // 商品图（ShareMaterialPicker）
        "share.images.title": "选择素材",
        "share.images.selected": "已选 {n} / {total}",
        "share.images.select_all": "全选",
        "share.images.deselect_all": "取消全选",
        "share.images.note": "图片来自平台商品信息；点图片看大图",
        "share.images.poster": "含二维码",
        "share.image.a11y": "第 {k} 张商品图",
        "share.image.select": "选择这张图",
        "share.image.selected": "已选，第 {n} 张",
        "share.image.failed": "图片加载失败",
        // 分享文案（ShareCopyEditor）
        "share.copy.confirmed": "已复制",
        "share.copy.failed": "复制失败，请重试",
        "share.copy.return": "返回编辑",
        "share.wechat_open_failed": "未能打开微信，请手动粘贴分享",
        "share.copy.title": "分享文案",
        "share.copy.edit": "编辑文案",
        "share.copy.edited": "已编辑",
        "share.copy.editing": "编辑中",
        "share.copy.done": "完成",
        "share.copy.include_title": "文案包含",
        "share.copy.edited_note": "复制文案、分享都用编辑后的文字；改勾选项会先提示",
        "share.copy.locked_note": "{fixed}与价格说明固定接在文案末尾，不能修改或删除",
        "share.copy.editing_ticks_note": "编辑时不能改勾选项，点「完成」或「取消」后再改",
        "share.copy.note": "可选内容随商品信息变化；文案不含收益金额，好友看到的价格以下单页为准",
        "share.include.required": "{label}（必选）",
        "share.editing_bar_note": "正在编辑文案，点「完成」或「取消」后才能复制和分享",
        // 口令 / 链接卡
        "share.tpwd.caption": "淘口令 · 好友复制后打开淘宝下单",
        "share.link.caption": "下单链接 · 好友打开链接下单",
        // BR-TEXT-14 表 C，首次和部分保存使用契约中的 share.saved / share.save_images.*。
        "share.save_images.dedup_all": "所选图片已保存到相册，没有重复保存",
        "share.save_images.dedup_one": "这张图片已保存到相册，没有重复保存",
        "share.saving": "保存中",
        "image_viewer.save_one": "保存这张",
        // 大图预览
        "share.preview.close": "关闭",
        "share.preview.position": "{k} / {n}",
    ]
}

/// 分享页文案来源：契约字典 → 分享草稿表 → 搜索 / 详情的文案来源（其草稿表与契约 fallback）；缺键返回空串。
struct AppShareTexts: SearchTexts {
    private let search = AppSearchTexts()

    func text(_ key: String) -> String {
        DefaultTexts.text(key) ?? ShareDraftTexts.drafts[key] ?? search.text(key)
    }

    func format(_ key: String, _ vars: [String: String]) -> String {
        guard DefaultTexts.text(key) == nil, let draft = ShareDraftTexts.drafts[key] else {
            return search.format(key, vars)
        }
        var result = draft
        for (name, value) in vars {
            result = result.replacingOccurrences(of: "{\(name)}", with: value)
        }
        return result.replacingOccurrences(of: "\\{[a-z0-9_]+\\}", with: "", options: .regularExpression)
    }
}

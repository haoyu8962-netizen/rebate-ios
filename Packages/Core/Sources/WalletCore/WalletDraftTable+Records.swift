import Foundation

// TODO(N-32) 待定稿，不得提审：提现记录、实名、劳务协议与收款账号的草稿文案（原文出处见 WalletDraftTexts 的说明）。
extension WalletDraftTexts {
    /// 提现记录（设计稿 WithdrawRecords*；BR-TEXT-06 / 07 / 08、BR-WDR-25，G08）。
    static let recordsPage: [String: String] = [
        "withdraw_records.title": "提现记录",
        "withdraw_records.month": "{year} 年 {month} 月",
        "withdraw_records.item": "提现 {amount}",
        "withdraw_records.channel_line": "{date} · {account}",
        "withdraw_records.expand": "展开详情",
        "withdraw_records.collapse": "收起详情",
        // 代拟（APP-09v-b）：读屏读记录行的展开状态（iOS 没有系统的「已展开」特性，用值表达；同订单筛选 order_list.filter.*）
        "withdraw_records.expanded": "已展开",
        "withdraw_records.collapsed": "已收起",
        "withdraw_records.end": "没有更多记录了",
        "withdraw_records.empty.title": "还没有提现记录",
        "withdraw_records.empty.desc": "申请提现后可以在这里查看进度",
        "withdraw_records.load_more": "加载更多",
        "withdraw_detail.amount": "申请金额",
        "withdraw_detail.fee": "手续费",
        "withdraw_detail.tax": "代扣个税",
        "withdraw_detail.net_label.expected": "预计到账",
        "withdraw_detail.net_label.actual": "实际到账",
        "withdraw_detail.payout": "收款账号",
        "withdraw_detail.created": "申请时间",
        "withdraw_detail.cs": "联系客服",
        "withdraw_detail.doubt": "对结果有疑问可以联系客服",
        "withdraw_detail.change_account": "修改收款账号",
        // 代拟：复制失败（APP-07 统一写入口记不下自写 hash 时）
        "withdraw_detail.copy_failed": "复制失败，请重试",
        // BR-TEXT-06 状态标题（未知编码「处理中」）
        "withdrawal_status.PENDING_REVIEW.title": "审核中",
        "withdrawal_status.APPROVED.title": "审核中",
        "withdrawal_status.PAYING.title": "打款中",
        "withdrawal_status.PAID_API.title": "已到账",
        "withdrawal_status.PAID_MANUAL.title": "已到账",
        "withdrawal_status.REJECTED.title": "未通过",
        "withdrawal_status.FAILED.title": "打款未成功",
        "withdrawal_status.UNKNOWN.title": "处理中",
        // G08 副文案草稿（金额由 CouliFormat 渲染，模板不加 ¥）
        "withdrawal.draft.frozen": "{amount} 已冻结",
        "withdrawal.draft.processing": "处理中，结果会通知你",
        "withdrawal.draft.paid": "已转入{payout_channel_name} {masked_account}，到账 {net}",
        "withdrawal.draft.tax": "已代扣个税 {tax}",
        "withdrawal.draft.returned": "{amount} 已退回可提现余额",
        "withdrawal.draft.returned.change_account": "{amount} 已退回可提现余额，可修改收款账号后重新提现",
        "withdrawal.draft.channel": "{payout_channel_name} {masked_account}",
        "withdrawal.draft.join": "；",
        // BR-TEXT-08 驳回原因（编码以 BR-WDR-10 为准）
        "withdraw_reject_reason.RISK_SUSPECT": "账户存在异常，需要核实，请联系客服",
        "withdraw_reject_reason.ORDER_ABNORMAL": "部分订单状态待核实，请稍后重新申请",
        "withdraw_reject_reason.PAYEE_INFO_INVALID": "收款信息有误，请核对后重新申请",
        "withdraw_reject_reason.USER_REQUEST": "已按你的要求取消本次提现，金额已退回余额",
        "withdraw_reject_reason.OTHER": "其他原因，请联系客服",
        "withdraw_reject_reason.NEGATIVE_BALANCE": "有订单被扣回，冻结金额已用于抵扣",
        // BR-TEXT-08 失败原因（非微信，支付宝错误码待沙箱核实）
        "withdraw_fail_reason.PAYEE_NOT_EXIST": "收款支付宝账号不存在",
        "withdraw_fail_reason.PAYEE_USER_INFO_ERROR": "收款账号姓名与实名信息不一致",
        "withdraw_fail_reason.PAYEE_ACCOUNT_STATUS_ERROR": "收款支付宝账号状态异常",
    ]

    /// 实名认证（设计稿 RealName / RealNameConsent；G01）、劳务协议（设计稿 LaborAgreement；G02）、收款账号（设计稿 PayoutAccount*；G12–G15）。
    static let identityPages: [String: String] = [
        "realname.title": "实名认证",
        "realname.intro": "提现前需要完成实名认证",
        "realname.intro_desc": "只支持 18 位居民身份证，用姓名和身份证号核验，不需要刷脸",
        "realname.name": "姓名",
        "realname.name_placeholder": "请输入身份证上的姓名",
        "realname.id_no": "身份证号",
        "realname.id_no_placeholder": "请输入 18 位身份证号",
        "realname.note_fixed": "实名信息提交后不能自行修改，如需更正请联系客服",
        "realname.note_age": "未满 14 周岁暂不能实名认证；未满 18 周岁时，每月提现金额有上限",
        "realname.submit": "提交认证",
        // 代拟（G01）：Release 构建里实名提交接口还没有契约
        "realname.unavailable": "实名认证暂未开放，请稍后再试",
        // 隐私政策第二稿第 3、8、10 节，核验服务商与未通过处理按 BR-ID-25。
        "realname.consent.title": "实名认证需要你单独同意",
        "realname.consent.item1": "首次提现或绑定收款账号时，凑狸需要核对你的身份和年龄，防止他人冒领",
        "realname.consent.item2": "我们将你的姓名和居民身份证号提交给阿里云实名认证服务比对，无需刷脸",
        "realname.consent.item3": "如果不同意，就无法绑定收款账号或提现，仍可浏览和搜索商品",
        "realname.consent.body_title": "实名信息如何保护",
        "realname.consent.body": "姓名和身份证号泄露可能导致身份被冒用。核验未通过，凑狸不保存姓名和身份证号。通过后加密保存，注销后依法需留存的涉税凭证将隔离保管。更正或删除请联系 App 客服。",
        "realname.consent.check": "我已阅读并同意以上说明",
        "realname.consent.ok": "同意并继续",
        "realname.consent.cancel": "暂不认证",
        // 代拟：实名完成后的轻提示
        "realname.done": "实名认证已完成",
        "labor.title": "劳务协议",
        "labor.intro": "首次提现前请单独签署劳务协议，留意服务内容、报酬和税费安排。有疑问或无法签署，请联系客服核对收益。",
        "labor.name": "劳务协议",
        "labor.version": "版本 {version}",
        "labor.fulltext_label": "协议全文",
        // 代拟（G02）：Release 构建里劳务协议接口还没有契约
        "labor.unavailable": "协议正文暂未提供",
        "labor.signed_note": "签署后可在「我的 → 设置 → 协议」查看已签版本",
        "labor.check": "我已阅读并同意《劳务协议》",
        "labor.sign": "同意并签署",
        // 代拟：签署完成后的轻提示
        "labor.done": "劳务协议已签署",
        "payout.title": "收款账号",
        "payout.intro": "提现会转入这里。每人同一时间只有 1 个收款账号",
        "payout.method": "收款方式",
        "payout.alipay": "支付宝",
        "payout.alipay_desc": "填写支付宝登录用的手机号或邮箱",
        "payout.bank": "本人借记卡",
        "payout.bank_desc": "只支持本人名下的借记卡，不支持信用卡",
        "payout.alipay_account": "支付宝账号",
        "payout.alipay_placeholder": "手机号或邮箱",
        "payout.card_no": "银行卡号",
        // 代拟（G12）：开户行由用户填写，设计稿是「按卡号自动识别」
        "payout.card_no_placeholder": "请输入银行卡号",
        "payout.bank_name": "开户行",
        "payout.bank_name_placeholder": "请输入开户行",
        "payout.payee": "收款人姓名",
        "payout.payee_placeholder": "请输入收款人姓名",
        "payout.payee_note": "须与实名认证的姓名一致",
        "payout.step_up_note": "保存时需要短信验证",
        "payout.bank_note": "保存时需要短信验证",
        "payout.save": "保存",
        "payout.saving": "保存中…",
        "payout.current": "当前收款账号",
        "payout.channel.alipay": "支付宝",
        "payout.channel.bank_card": "银行卡",
        // BR-ID-33 细则「收款账号的脱敏格式」（G15，待确认摘要本机生成）
        "payout.bank_tail": "{bank} 尾号 {tail}",
        "payout.payee_label": "收款人",
        "payout.remaining_label": "本月还能变更",
        "payout.remaining": "{n} 次",
        "payout.change": "更换收款账号",
        "payout.bound_note": "收款账号不能解绑，只能更换。更换需要短信验证，每月能变更的次数有限",
        // 设计稿 PayoutAccountBlocked
        "payout.blocked.desc": "收款账号没有保存。如有疑问，可以联系客服申诉，客服核实后会帮你登记。",
        // 代拟：保存成功的轻提示
        "payout.saved": "收款账号已保存",
        "payout.load_failed": "加载失败",
    ]
}

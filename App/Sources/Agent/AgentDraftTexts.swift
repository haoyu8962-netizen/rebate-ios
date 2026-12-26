import Foundation

enum AgentDraftTexts {
    static let feedback = ["agent.draft.like": "有帮助", "agent.draft.dislike": "没帮助"]

    // UI-r3 第 4 批新稿文案，字典暂无对应键。
    static let page = [
        "agent.draft.title": ShellDraftTexts.tabAgent,
        "agent.draft.info": "关于 AI 助手",
        "agent.draft.hero_title": "今天想买什么？",
        "agent.draft.hero_hint": "试试说出商品和规格",
        "agent.draft.chip.help": "订单帮助",
        "agent.draft.chip.wallet": "查余额",
        "agent.draft.view_order": "查看订单",
        // BR-ID-14 拒绝后的说明与按钮；规则写了要有，字典没给原句，随同意文本一起待法务定稿。
        "agent.draft.consent_needed": "同意后才能使用 AI 助手",
        "agent.draft.consent_needed_hint": "不同意也不影响搜索、下单和查看订单。",
        "agent.draft.consent_again": "重新同意",
        // 隐私中心【撤回 AI 服务同意】：与安卓、鸿蒙同名同句（BR-TEXT-14 表 D，待法务定稿）；正文多写一句其他功能不受影响。
        "agent.draft.withdraw.row": "撤回 AI 服务同意",
        "agent.draft.withdraw.confirm_title": "撤回 AI 服务同意？",
        "agent.draft.withdraw.confirm_body":
            "撤回后会中止当前回答，暂停使用助手和查看历史对话。历史记录不会自动删除，可联系客服申请删除。再次使用需重新同意。",
        "agent.draft.withdraw.confirm": "撤回",
        "agent.draft.withdraw.cancel": "取消",
        "agent.draft.withdraw.done": "已撤回 AI 服务同意",
    ]

    // 隐私政策第二稿第 5、8、10 节。待法务定稿，发布构建不以草稿取得同意。
    #if DEBUG
    static let consent = [
        "title": "使用 AI 助手前，请先确认",
        "notice": """
        为理解你的问题并生成回答，凑狸会按需将对话、搜索词和必要的上下文发给阿里云内容安全服务审核，由阿里云百炼的通义千问处理。

        提交给模型前，我们会遮盖可识别的手机号、证件号和长数字串。姓名、地址可能无法识别，请勿输入自己或他人的隐私、密码或验证码。

        真实对话不用于训练模型。对话原文、回复和调用记录拟保留 190 天。注销时清除对话原文，仅保留依法必要的日志。

        拒绝只影响 AI 助手。你可在设置中撤回授权，停止处理并暂停查看历史。撤回不会自动删除记录，查阅或删除请联系 App 客服或发邮件至 support@couliapp.com。
        """,
        "check": "我已阅读并同意以上说明",
        "agree": "同意并使用",
        "decline": "暂不使用",
    ]
    #else
    static let consent: [String: String] = [:]
    #endif
}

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
            "撤回后当前对话会清空，下次使用 AI 助手需要重新同意。搜索、下单和返利不受影响。",
        "agent.draft.withdraw.confirm": "撤回",
        "agent.draft.withdraw.cancel": "取消",
        "agent.draft.withdraw.done": "已撤回 AI 服务同意",
    ]

    // 待法务定稿，发布构建不以草稿取得同意。
    #if DEBUG
    static let consent = [
        "title": "使用 AI 助手前，请先确认",
        "notice": "对话内容和搜索词将发送给阿里云通义千问\n对话日志保存期限为 190 天\n请勿输入他人姓名、地址等个人信息\n[待定：同意文本其余正文]",
        "check": "我已阅读并同意以上说明",
        "agree": "同意并使用",
        "decline": "暂不使用",
    ]
    #else
    static let consent: [String: String] = [:]
    #endif
}

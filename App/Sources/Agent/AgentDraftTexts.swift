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

import Foundation

enum AgentDraftTexts {
    static let feedback = ["agent.draft.like": "有帮助", "agent.draft.dislike": "没帮助"]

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

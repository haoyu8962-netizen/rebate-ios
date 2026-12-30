/// BR-ID-40。个人信息副本页的草稿文案，待确认，不得提审。入口使用既有 risk_notice.data_copy_entry。
enum DataCopyDraftTexts {
    static let drafts: [String: String] = [
        "data_copy.title": "个人信息副本",
        "data_copy.detail": "请在有效期内下载并妥善保管。解压时请使用发到绑定手机号的短信提取码。",
        "data_copy.generated": "生成于 {time}",
        "data_copy.expires": "有效期至 {time}",
        "data_copy.download": "下载副本",
        "data_copy.empty": "暂无可下载的副本",
        "data_copy.unavailable": "这份副本已不可下载",
        "data_copy.failed": "暂时无法获取副本，请稍后重试",
    ]
}

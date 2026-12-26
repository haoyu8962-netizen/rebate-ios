import Foundation

/// 搜索框点【搜索】才分流。链接、口令及邀请文字不能作为关键词发送、进入历史或保存到场景恢复数据。
public enum SearchInput: Equatable, Sendable {
    case keyword
    case product(upload: String, title: String?)
    case unsupported
    case unrecognized
    case tooLong
    case tooMany

    /// 只作本机判断，不改写用户原文。也用于清理旧版本可能写入历史的链接。
    public static func isKeyword(_ raw: String) -> Bool {
        guard ClipboardText.canScan(raw) else { return false }
        let form = ClipboardText.nfkc(raw)
        let text = (form.removingPercentEncoding ?? form).lowercased()
        let markers = ["://", "http:", "https:", "www.", "邀请码", "验证码", "提取码", "登录码", "口令",
                       "access_token=", "authorization=", "password=", "sessionid=", "auth_code="]
        let excluded = #"[a-z0-9-]+\.[a-z]{2,}(?![a-z])|[/\\]cz\d{4}|[@¥$€£₤₳¢₴₰\p{Cf}]|\d(?:[\p{Zs}\-‐‑–]*\d){10}"#
        return !markers.contains(where: text.contains) &&
            text.range(of: excluded, options: .regularExpression) == nil &&
            !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    /// 只提交允许的平台候选与可公开的商品名。同一次多条候选不拆请求、不截断。
    public static func resolve(_ text: String, rules: ClipboardRules, shareDomains: [String]) -> Self {
        guard ClipboardText.canScan(text), ClipboardText.length(text) <= rules.maxLength else { return .tooLong }
        let links = ClipboardClassifier.productLinks(text, shareDomains: shareDomains, rules: rules)
        if ClipboardClassifier.productRejection(text, links: links, rules: rules) == nil {
            var seen: Set<String> = []
            let unique = links.filter { seen.insert($0).inserted }
            guard unique.count <= rules.maxUploadLinks else { return .tooMany }
            return .product(
                upload: ClipboardText.uploadText(links: unique, text: text, maxLinks: rules.maxUploadLinks),
                title: ClipboardText.productTitleHint(text)
            )
        }
        if isKeyword(text) {
            return .keyword
        }
        if !ClipboardText.links(text).isEmpty || disabledCandidate(text, rules: rules, shareDomains: shareDomains) {
            return .unsupported
        }
        return .unrecognized
    }

    /// 配置停用的平台或口令仍属于商品候选，手动查返利只在本地给不支持的说明。
    public static func disabledCandidate(_ text: String, rules: ClipboardRules, shareDomains: [String]) -> Bool {
        guard rules.limits != ClipboardLimits(), ClipboardText.canScan(text) else { return false }
        var bundled = rules
        bundled.limits = ClipboardLimits()
        return ClipboardClassifier.productLinks(text, shareDomains: shareDomains, rules: rules).isEmpty &&
            !ClipboardClassifier.productLinks(text, shareDomains: shareDomains, rules: bundled).isEmpty
    }
}

import Foundation

/// 搜索框点【搜索】才分流。链接、口令及邀请文字不能作为关键词发送、进入历史或保存到场景恢复数据。
public enum SearchInput: Equatable, Sendable {
    case keyword
    case invite(code: String)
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
        return !isMaterial(text) && !markers.contains(where: text.contains) &&
            text.range(of: excluded, options: .regularExpression) == nil &&
            !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    // 明示的线报无可用链接时留在本地。保留普通关键词，如「衣服面料素材」「线报」。
    private static func isMaterial(_ text: String) -> Bool {
        ["线报素材", "【线报】", "[线报]", "线报:", "线报 "].contains(where: text.contains)
    }

    /// 促销原文的首行可能是群名、联系说明等。仅提供有明确引号且通过本地复核的商品名。
    public static func titleHint(_ text: String) -> String? {
        guard ClipboardText.canScan(text) else { return nil }
        let material = isMaterial(ClipboardText.nfkc(text))
        guard !material || ClipboardText.quotedTitle(text) != nil,
              let title = ClipboardText.productTitleHint(text), isKeyword(title) else { return nil }
        return title
    }

    /// X-74：一批链接只发一次，商品名仅作手选「用商品名搜索」的本地候选。
    /// 线报只取支持的链接。没有链接的普通商品口令仍可查返利，邀请只能经确认。
    public static func resolve(_ text: String, rules: ClipboardRules, shareDomains: [String]) -> Self {
        guard ClipboardText.canScan(text), ClipboardText.length(text) <= rules.maxLength else { return .tooLong }
        let material = isMaterial(ClipboardText.nfkc(text))
        let linksOnly = material || !ClipboardText.links(text).isEmpty
        let candidates = ClipboardCandidate.extract(text, rules: rules, shareDomains: shareDomains, capped: false)
        let links = candidates.filter { !linksOnly || $0.kindRaw == "url" }.map(\.raw)
        if ClipboardClassifier.productRejection(text, links: links, rules: rules) == nil {
            var seen: Set<String> = []
            let unique = links.filter { seen.insert($0).inserted }
            guard unique.count <= rules.maxUploadLinks else { return .tooMany }
            return .product(upload: unique.joined(separator: "\n"), title: titleHint(text))
        }
        if material {
            return .unrecognized
        }
        if ClipboardClassifier.inviteTriggered(text, shareDomains: shareDomains, rules: rules),
           let code = InviteCodeExtractor.extract(text) {
            return .invite(code: code)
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

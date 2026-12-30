import CryptoKit
import Foundation

/// 本地过滤规则（F-CLIP-02、BR-INV-04 细则；规则空白 G02、G03、G14）。包内默认取原文数值：长度 10～500、排除不超过 20 位的纯数字或
/// 纯字母数字、排除词表为空；邀请触发前提为文本含 `config.share_domains` 任一域名的 `/i/{code}` 落地页，或含「邀请码」字样。
/// 三端同名（iOS / Android / 鸿蒙 ClipboardRules）。
///
/// TODO(N-30) G02：`config.clipboard` 在契约里是 FreeForm，键名与类型没定，`fromConfig` 不按猜测的键名解析，一律用包内默认。
public struct ClipboardRules: Sendable, Equatable {
    public static let defaultMinLength = 10
    public static let defaultMaxLength = 500
    public static let defaultPureAlnumMax = 20
    public static let defaultMaxLinks = 3
    public static let inviteKeywordDefault = "邀请码"

    public var limits = ClipboardLimits()
    public var minLength: Int
    public var maxLength: Int
    /// 不超过这个长度的纯数字 / 纯字母数字文本排除（F-CLIP-02）。
    public var pureAlnumMaxLength: Int
    public var excludedWords: [String]
    /// 邀请触发字样（BR-INV-04 细则「含『邀请码』字样」）。
    public var inviteKeyword: String
    /// 上传的链接最多几个（G04：按出现顺序）。
    public var maxUploadLinks: Int

    public init(
        minLength: Int = defaultMinLength,
        maxLength: Int = defaultMaxLength,
        pureAlnumMaxLength: Int = defaultPureAlnumMax,
        excludedWords: [String] = [],
        inviteKeyword: String = inviteKeywordDefault,
        maxUploadLinks: Int = defaultMaxLinks
    ) {
        self.minLength = minLength
        self.maxLength = maxLength
        self.pureAlnumMaxLength = pureAlnumMaxLength
        self.excludedWords = excludedWords
        self.inviteKeyword = inviteKeyword
        self.maxUploadLinks = maxUploadLinks
    }

    public static let defaults = ClipboardRules()

    /// 下发的 config.clipboard（FreeForm）→ 规则。TODO(N-30) G02：结构未定，任何下发值都认不出，整体忽略、用包内默认（不按猜测的键名
    /// 解析）。契约定下键名后在这里解析，认不出的结构仍整体回落。
    public static func fromConfig(_: Any?) -> ClipboardRules {
        defaults
    }
}

/// 文本片段的抽取（G04、BR-TEXT-14 的 30132 预填规则）：只在内存里做，原文不落盘、不进日志。
public enum ClipboardText {
    /// http(s) 链接：只取 ASCII URL 字符，遇到空白、全角与中文标点即止（G03、G04）。
    static let linkPattern = "(?i)https?://[A-Za-z0-9\\-._~:/?#\\[\\]@!$&'()*+,;=%]+"
    private static let titlePattern = "「([^「」]+)」"

    /// 先限制原始输入大小，再做归一化和匹配。商品规则的标量数与链接条数还会单独检查。
    static func canScan(_ value: String) -> Bool {
        value.utf8.count <= ParseInputService.maxTextLength * 4
    }

    public static func links(_ text: String) -> [String] {
        matches(linkPattern, in: text).map(\.0)
    }

    /// 「」内的第一段文字（去掉首尾空白）；没有为 nil。
    public static func quotedTitle(_ text: String) -> String? {
        guard let group = matches(titlePattern, in: text).first?.1 else { return nil }
        let trimmed = group.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 30132【用商品名搜索】的预填（BR-TEXT-14：「」内或首行商品名，提取不到留空）。
    public static func searchPrefill(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let title = quotedTitle(text) {
            return title
        }
        return text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }

    /// 只给无商品名时的站内搜索使用。链接、渠道口令、验证码等不能进入搜索路由或历史。
    public static func productTitleHint(_ input: String?, extracted: Bool = false) -> String? {
        guard let input, canScan(input) else { return nil }
        let quoted = extracted ? input : quotedTitle(input)
        guard let title = (quoted ?? searchPrefill(input))?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty, title.unicodeScalars.count <= 100,
              !title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        // 全角或带不可见字符的链接也不预填。仅用于判别，保留原商品名。
        let normalized = nfkc(title).lowercased()
        let markers = ["://", "www.", "@", "$", "¥", "验证码", "口令", "邀请码", "动态码", "登录码", "提取码",
                       "身份证", "银行卡号", "收件人", "密码", "手机号", "联系方式", "password", "access_token"]
        // 中文与数字之间没有单词边界。全角数字、空格或短横线分隔的号码同样不能作为商品名。
        let excluded = #"[a-z0-9-]+\.[a-z]{2,}(?![a-z])|\d(?:[\p{Zs}\-‐‑–]*\d){5}|/cz\d{4}|[€£₤₳¢₴₰\p{Cf}]"#
        guard !markers.contains(where: normalized.contains),
              normalized.range(of: excluded, options: .regularExpression) == nil,
              quoted != nil || normalized.contains(where: { $0.isWhitespace || !$0.isASCII }) else { return nil }
        return title
    }

    /// 上传内容（G04）：链接（最多 maxLinks 个，按出现顺序）加「」内的标题，换行连接；原文其余部分不上传。
    public static func uploadText(links: [String], text: String, maxLinks: Int) -> String {
        let items = Array(links.prefix(max(0, maxLinks)))
        guard !items.isEmpty else { return "" }
        guard let title = quotedTitle(text).flatMap({ productTitleHint($0, extracted: true) }) else {
            return items.joined(separator: "\n")
        }
        return (items + [title]).joined(separator: "\n")
    }

    /// NFKC 规范化（全角 → 半角等，BR-INV-04 细则）。
    public static func nfkc(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
    }

    /// 本机记录用的 hash（G08：原文 UTF-8 字节的 SHA-256，十六进制）。
    public static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 按 Unicode 标量计的长度（与 Android 的 codePointCount 一致）。
    public static func length(_ text: String) -> Int {
        text.unicodeScalars.count
    }

    /// (整段匹配, 第一个分组)。
    static func matches(_ pattern: String, in text: String) -> [(String, String?)] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let whole = Range(match.range, in: text) else { return nil }
            var group: String?
            if match.numberOfRanges > 1, let first = Range(match.range(at: 1), in: text) {
                group = String(text[first])
            }
            return (String(text[whole]), group)
        }
    }
}

/// 邀请码抽取（BR-INV-04 细则）：NFKC 后转大写，按 `(?<![0-9A-Z])[2-9A-HJ-NP-Z]{6}(?![0-9A-Z])` 取第一个匹配；不判断触发前提。
public enum InviteCodeExtractor {
    private static let pattern = "(?<![0-9A-Z])[2-9A-HJ-NP-Z]{6}(?![0-9A-Z])"

    public static func extract(_ text: String) -> String? {
        guard ClipboardText.canScan(text) else { return nil }
        return ClipboardText.matches(pattern, in: ClipboardText.nfkc(text).uppercased()).first?.0
    }
}

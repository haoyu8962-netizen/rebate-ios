import Foundation

enum AgentPlainText {
    // 与 Android 的兜底同类。前向字符边界避免长英文单词触发反复回溯。
    private static let pattern = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9+.\-])[A-Za-z][A-Za-z0-9+.\-]*://\S*"# +
            #"|(?i:www\.)\S+|/CZ[0-9]{4} [A-Za-z0-9]{8,16}/|([￥¥$€£₤₳¢₴₰])[A-Za-z0-9]{8,16}\1"#
    )
    private static let markers = CharacterSet(charactersIn: ":.￥¥$€£₤₳¢₴₰/")

    static func clean(_ input: String) -> String {
        guard input.rangeOfCharacter(from: markers) != nil else { return input }
        guard let pattern else { return "" }
        return pattern.stringByReplacingMatches(
            in: input, range: NSRange(input.startIndex..., in: input), withTemplate: ""
        )
    }
}

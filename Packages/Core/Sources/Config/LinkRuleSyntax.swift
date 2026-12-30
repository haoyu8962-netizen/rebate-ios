import Foundation

/// specs/link-patterns.yaml。配置落盘和 WebView 解析共用校验，防止一方收下另一方不能匹配的表。
package enum LinkRuleSyntax {
    package static func host(_ name: String) -> Bool {
        guard name.utf8.count <= 253, name.contains(".") else { return false }
        let labels = name.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard let last = labels.last, !last.allSatisfy(\.isNumber),
              !(last.hasPrefix("0x") && last.dropFirst(2).allSatisfy(\.isHexDigit)) else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    /// 路径模式是通配符，不是正则：`**` 匹配任意字符（含斜杠与换行），`*` 匹配不含斜杠的任意字符，其余按字面、区分大小写，
    /// 整条路径匹配。写法不合格时为 nil，与服务端一致。
    package static func compile(_ raw: String) -> NSRegularExpression? {
        guard isPathPattern(raw) else { return nil }
        // 先整条转义（`*` 变成 `\*`）再逐码元替换：默认的字符串查找按 Character，会漏掉后面紧跟组合字符的星号。
        let body = NSRegularExpression.escapedPattern(for: raw)
            .replacingOccurrences(of: #"\*\*"#, with: "(?s:.*)", options: .literal)
            .replacingOccurrences(of: #"\*"#, with: "[^/]*", options: .literal)
        return try? NSRegularExpression(pattern: "\\A" + body + "\\z")
    }

    /// 与契约检查同一条件：以 `/` 开头，不含 `?`、`#`、`%` 与空白。空白按 JS `\s` 取（契约检查用它）：含 U+FEFF、不含 U+0085，
    /// 与 Swift 的 isWhitespace 差这两个。
    private static func isPathPattern(_ raw: String) -> Bool {
        raw.unicodeScalars.first == "/" && !raw.unicodeScalars.contains { scalar in
            "?#%\u{FEFF}".unicodeScalars.contains(scalar) || (scalar.properties.isWhitespace && scalar != "\u{85}")
        }
    }
}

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

    /// 路径整段匹配，* 不跨斜杠，** 跨斜杠与换行。句点、括号等其余字符按字面量。
    package static func compile(_ raw: String) -> NSRegularExpression? {
        if raw.hasPrefix("^/") {
            // 早期 LKG 和跨端回归向量使用显式带锚点的表达式。
            return try? NSRegularExpression(pattern: raw)
        }
        guard raw.first == "/", !raw.contains(where: { $0.isWhitespace || "?#%".contains($0) }) else { return nil }
        let parts = raw.components(separatedBy: "**").map { chunk in
            chunk.components(separatedBy: "*").map(NSRegularExpression.escapedPattern(for:)).joined(separator: "[^/]*")
        }
        let body = parts.joined(separator: "(?s:.*)")
        return try? NSRegularExpression(pattern: "\\A" + body + "\\z")
    }
}

import CouliNetwork
import Foundation

/// 线上协议使用与 tools/launch/agreements.py 一致的纯文字表示。链接目标只作为文字保留，
/// 不打开网络资源。出现不能完整表示的内容时整篇不采纳，不能展示截断正文供用户同意。
enum AgreementText {
    private typealias Node = [String: Any]
    private enum Invalid: Error {
        case document
    }

    static func document(_ source: AgreementPublication, replacing base: BundledAgreement) -> BundledAgreement? {
        let info = source.metadata
        guard source.isValid(for: base.type), info.version >= base.version,
              info.version != base.version || base.textSHA256 == info.textSHA256,
              let blocks = try? render(source.body) else { return nil }
        let document = BundledAgreement(
            type: info.type, version: info.version, title: base.title, blocks: blocks,
            textSHA256: info.textSHA256, articleID: info.articleID, articleVersion: info.articleVersion
        )
        return document.isValid(published: true) ? document : nil
    }

    static func render(_ body: String) throws -> [BundledAgreement.Block] {
        guard !body.isEmpty, body.utf16.count <= 200_000,
              let node = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? Node,
              node["type"] as? String == "doc" else { throw Invalid.document }
        var blocks: [BundledAgreement.Block] = []
        try append(node, depth: 0, prefix: "", to: &blocks)
        guard blocks.contains(where: { $0.style != .heading }) else { throw Invalid.document }
        return blocks
    }

    private static func children(_ node: Node, key: String = "content") throws -> [Node] {
        guard let value = node[key] else { return [] }
        guard let array = value as? [Node] else { throw Invalid.document }
        return array
    }

    private static func inline(_ node: Node) throws -> String {
        let kind = node["type"] as? String
        if kind == "hardBreak" {
            return "\n"
        }
        guard kind == "text", var text = node["text"] as? String else { throw Invalid.document }
        for mark in try children(node, key: "marks") {
            switch mark["type"] as? String {
            case "italic", "bold": continue
            case "link":
                guard let target = (mark["attrs"] as? Node)?["href"] as? String,
                      target.hasPrefix("https://") || target.hasPrefix("mailto:") || target.hasPrefix("tel:")
                else { throw Invalid.document }
                if target != text {
                    text += "（" + target + "）"
                }
            default: throw Invalid.document
            }
        }
        return text
    }

    private static func append(
        _ node: Node, depth: Int, prefix: String, to blocks: inout [BundledAgreement.Block]
    ) throws {
        guard depth <= 20, let kind = node["type"] as? String else { throw Invalid.document }
        switch kind {
        case "paragraph", "heading":
            let text = try children(node).map(inline).joined()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let style: BundledAgreement
                .BlockStyle = kind == "heading" ? .heading : (prefix.isEmpty ? .paragraph : .item)
            blocks.append(BundledAgreement.Block(role: nil, style: style, text: prefix + text))
        case "orderedList", "bulletList":
            let start = try listStart(node)
            for (index, child) in try children(node).enumerated() {
                guard child["type"] as? String == "listItem" else { throw Invalid.document }
                let item = kind == "orderedList" ? "\(start + index). " : "• "
                try append(child, depth: depth + 1, prefix: item, to: &blocks)
            }
        case "doc", "blockquote", "listItem":
            for (index, child) in try children(node).enumerated() {
                try append(child, depth: depth + 1, prefix: index == 0 ? prefix : "", to: &blocks)
            }
        case "horizontalRule": break
        default: throw Invalid.document
        }
    }

    private static func listStart(_ node: Node) throws -> Int {
        guard let raw = node["attrs"], !(raw is NSNull) else { return 1 }
        guard let attributes = raw as? Node else { throw Invalid.document }
        guard let value = attributes["start"] else { return 1 }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let start = Int32(number.stringValue), start > 0 else { throw Invalid.document }
        return Int(start)
    }
}

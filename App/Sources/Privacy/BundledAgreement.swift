import Foundation
import Router

/// BR-ID-11：App 签名保护的纯文本副本。只读四个公开类型，不接管劳务协议或其他需鉴权的网页。
struct BundledAgreement: Decodable, Sendable {
    enum BlockStyle: String, Decodable, Sendable {
        case heading, paragraph, item
    }

    struct Block: Decodable, Sendable {
        let style: BlockStyle
        let text: String
    }

    let type: String
    let version: Int32
    let title: String
    let blocks: [Block]
    let textSHA256: String?
    let articleID: String?
    let articleVersion: Int32?

    func isValid(published: Bool) -> Bool {
        guard version > 0, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !blocks.isEmpty, blocks.contains(where: { $0.style != .heading }),
              blocks.allSatisfy({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return false }
        guard published else { return true }
        return articleID?.isEmpty == false && (articleVersion ?? 0) > 0
            && textSHA256?.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    }
}

struct BundledAgreements: Decodable, Sendable {
    enum Status: String, Decodable, Sendable {
        case reviewDraft = "review_draft"
        case published
    }

    static let types: Set<String> = ["privacy", "agreement", "sdk_list", "collect_list"]
    static let current: Self? = {
        guard let url = Bundle.main.url(forResource: "BundledAgreements", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)
    }()

    let format: Int
    let status: Status
    let documents: [BundledAgreement]

    static func decode(_ data: Data) -> Self? {
        guard data.count <= 4 * 1024 * 1024,
              let result = try? JSONDecoder().decode(Self.self, from: data), result.format == 1,
              result.documents.count == types.count, Set(result.documents.map(\.type)) == types,
              result.documents.allSatisfy({ $0.isValid(published: result.status == .published) })
        else { return nil }
        return result
    }

    func document(type: String) -> BundledAgreement? {
        documents.first { $0.type == type }
    }

    /// 指定版本只能精确匹配。已验签且服务器发布了更新版本时，正常走 /agreement，绝不把旧文档当新版本展示。
    func localCopy(for destination: RouteDestination, legal: String?, trusted: Bool) -> BundledAgreement? {
        guard destination.route == "Agreement",
              let type = destination.params["type"]?.stringValue,
              let document = document(type: type) else { return nil }
        if let requested = destination.params["version"] {
            guard case let .integer(version) = requested, version == Int64(document.version) else { return nil }
            return document
        }
        if trusted, let legal, let versions = try? JSONDecoder().decode(
            [String: Version].self, from: Data(legal.utf8)
        ), let newest = versions[type]?.version, newest > document.version {
            return nil
        }
        return document
    }

    private struct Version: Decodable {
        let version: Int32?
    }
}

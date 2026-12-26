import CryptoKit
import Foundation
import Generated

/// BR-ID-11。只接受协议元数据指定的已发布正文，从缓存读回时同样校验。
public struct AgreementMetadata: Codable, Equatable, Sendable {
    public let type: String
    public let version: Int32
    public let articleID: String
    public let articleVersion: Int32
    public let textSHA256: String

    private enum CodingKeys: String, CodingKey {
        case type, version
        case articleID = "article_id"
        case articleVersion = "article_version"
        case textSHA256 = "text_sha256"
    }

    func accepts(type: String) -> Bool {
        self.type == type && AgreementPublication.types.contains(type) && version > 0 && articleVersion > 0
            && articleID.range(of: #"\A[0-9a-zA-Z_-]{1,64}\z"#, options: .regularExpression) != nil
            && textSHA256.range(of: #"\A[0-9a-f]{64}\z"#, options: .regularExpression) != nil
    }
}

public struct AgreementPublication: Codable, Equatable, Sendable {
    public static let types: Set<String> = ["privacy", "agreement", "sdk_list", "collect_list"]
    public let metadata: AgreementMetadata
    public let body: String

    public func isValid(for type: String) -> Bool {
        guard metadata.accepts(type: type), !body.isEmpty, body.utf16.count <= 200_000 else { return false }
        let hash = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
        return metadata.textSHA256 == hash
    }
}

private struct AgreementArticle: Decodable {
    let id: String
    let version: Int32
    let category: String
    let body: String

    private enum CodingKeys: String, CodingKey {
        case id = "article_id"
        case category, version, body
    }
}

extension ApiClient {
    /// 不向通用 getArticle 开放未同意时的访问权限。只能按四种固定类型发起，第二次请求的文章 ID 和
    /// 版本必须来自同一环境的协议接口。全程不读令牌、设备凭据，不触发登录、刷新或其它业务恢复动作。
    public func currentAgreement(type: String) async -> AgreementPublication? {
        guard AgreementPublication.types.contains(type) else { return nil }
        let ticket = currentEpoch
        guard let meta: AgreementMetadata = await agreementData(
            "getAgreementVersion", parameters: ["type": type], ticket: ticket
        ), meta.accepts(type: type) else { return nil }
        guard let article: AgreementArticle = await agreementData(
            "getArticle", parameters: ["article_id": meta.articleID], query: "version=\(meta.articleVersion)",
            ticket: ticket
        ), article.id == meta.articleID, article.version == meta.articleVersion,
        article.category == "agreement" else { return nil }
        let result = AgreementPublication(metadata: meta, body: article.body)
        return result.isValid(for: type) && currentEpoch == ticket && !Task.isCancelled ? result : nil
    }

    private func agreementData<T: Decodable>(
        _ id: String, parameters: [String: String], query: String? = nil, ticket: UInt64
    ) async -> T? {
        let context = await readContext()
        guard !Task.isCancelled, ticket == currentEpoch, context.environmentSettled,
              let base = context.apiBaseURL, let operation = ApiOperations.byId(id),
              operation.auth == "none", operation.isRead, !operation.signed,
              let url = Self.buildURL(base, operation.pathTemplate, parameters, query) else { return nil }
        var headers = anonymousHeaders()
        headers["Cache-Control"] = "no-cache"
        let request = PreparedRequest(method: operation.method, url: url, headers: headers, body: nil)
        let ready = Ready(
            request: request, idempotencyKey: nil, accessToken: nil, account: nil, generation: currentGeneration,
            sessionWithoutAccess: false
        )
        var options = RunOptions(epoch: ticket)
        options.callValid = { true }
        let sent = await sendOnce(ready, timeoutMillis: RetryPolicy.forOperation(operation).timeoutMillis, options)
        guard !Task.isCancelled, ticket == currentEpoch,
              case let .written(.response(200, _, body)) = sent, body.count <= 2 * 1024 * 1024,
              let envelope = Envelope.parse(body), envelope.code == 0,
              let data = JSONFields.encode(envelope.data) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

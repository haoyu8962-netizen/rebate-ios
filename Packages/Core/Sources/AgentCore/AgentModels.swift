import Foundation
import ProductSearch

public struct AgentAvailability: Hashable, Sendable {
    public let available: Bool
    public let examples: [String]
    public let filing: String
    public let consentVersion: Int?

    public init(config: String) {
        let snapshot = try? JSONDecoder().decode(Snapshot.self, from: Data(config.utf8))
        let visible = snapshot?.features?.flags?["agent.entry.visible"]
        let agent = snapshot?.agent
        available = agent?.enabled == true && visible == true
        examples = agent?.examples?.filter { !$0.isEmpty && $0.unicodeScalars.count <= 500 } ?? []
        filing = agent?.filingText ?? ""
        let version = snapshot?.legal?.aiThirdParty?.version ?? 0
        consentVersion = (1...Int(Int32.max)).contains(version) ? version : nil
    }
}

private struct Snapshot: Decodable {
    struct Agent: Decodable {
        let enabled: Bool
        let examples: [String]?
        let filingText: String?
    }

    struct Features: Decodable { let flags: [String: Bool]? }
    struct Version: Decodable { let version: Int }
    struct Legal: Decodable { let aiThirdParty: Version? }

    let agent: Agent?
    let features: Features?
    let legal: Legal?
}

private extension Snapshot.Agent {
    enum CodingKeys: String, CodingKey {
        case enabled, examples
        case filingText = "filing_text"
    }
}

private extension Snapshot.Legal {
    enum CodingKeys: String, CodingKey {
        case aiThirdParty = "ai_third_party"
    }
}

public enum AgentContext: Hashable, Sendable {
    // BR-AI-01 首版不附带剪贴板原文。用户手工粘贴的文字仍可作为可编辑的消息发送。
    case product(String), order(String)

    var values: [String: String] {
        switch self {
        case let .product(key): ["product_key": key]
        case let .order(id): ["order_id": id]
        }
    }
}

public struct ChatProduct: Identifiable, Sendable {
    public let id: String
    public let payload: Data
    public let platform: String
    public internal(set) var instance = UUID()
    /// 停购提示跟随同一回复里的同一商品，价格等内容的写回只认当次展示实例。
    public internal(set) var noticeInstance: UUID

    public var fields: [String: Any] {
        (try? JSONSerialization.jsonObject(with: payload) as? [String: Any]) ?? [:]
    }

    init?(_ object: [String: Any]) {
        guard let id = object["card_id"] as? String, !id.isEmpty,
              let key = object["product_key"] as? String, !key.isEmpty,
              let platform = object["platform"] as? String, !platform.isEmpty,
              let payload = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        self.id = id
        self.payload = payload
        noticeInstance = instance
        self.platform = platform
    }
}

public struct ChatCard: Identifiable, Sendable {
    public let id: String
    public internal(set) var products: [ChatProduct]
    let isQuote: Bool
    public internal(set) var productNotice: AgentProductNotice?
    public internal(set) var filtered = false
    public let fallback: String
    public let noticeKey: String?
    public let actions: [ChatSuggestion]
    public let info: AgentInfoCard?
    let blockedGuide: String?

    init?(_ card: [String: Any]) {
        guard let id = card["card_id"] as? String, !id.isEmpty,
              let type = card["type"] as? String, let fallback = card["fallback_text"] as? String
        else { return nil }
        self.id = id
        self.fallback = AgentPlainText.clean(fallback)
        let value = (AgentCardValidation.integer(card["schema_version"]) ?? 0) > 0
            ? (card["data"] as? [String: Any] ?? [:]) : [:]
        if type == "notice", let key = value["text_key"] as? String, key.hasPrefix("agent.notice."),
           ["info", "warn"].contains(value["level"] as? String ?? ""),
           let source = value["actions"] as? [[String: Any]], ChatSuggestion.list(source).count == source.count {
            noticeKey = key
            actions = ChatSuggestion.list(source)
        } else {
            noticeKey = nil
            actions = []
        }
        info = AgentInfoCard(type: type, data: value)
        blockedGuide = AgentInfoCard.blockedGuide(type: type, data: value)
        isQuote = type == "rebate_quote"
        let raw = AgentCardValidation.products(type, value)
        let items = raw.filter { ProductStop.initialReason($0) == nil }
        filtered = !raw.isEmpty && items.isEmpty
        if isQuote, let item = raw.first, let reason = ProductStop.initialReason(item) {
            productNotice = AgentProductNotice(initial: reason, item: item)
        }
        // 历史 grid 与新 list 共用一列。缺字段或编号重复就整卡显示服务端降级文案，不混淆序号。
        let mapped = items.compactMap { AgentCardValidation.product($0) ? ChatProduct($0) : nil }
        products = mapped.count == items.count && !mapped.contains { $0.id == id } &&
            Set(mapped.map(\.id)).count == mapped.count ? mapped : []
    }
}

public struct ChatSuggestion: Sendable {
    public let title: String
    public let message: String

    static func list(_ value: Any?) -> [ChatSuggestion] {
        let items = value as? [[String: Any]] ?? []
        return items.prefix(3).compactMap { item in
            guard let text = item["text"] as? String, let message = item["send_text"] as? String,
                  !text.isEmpty, !message.isEmpty, message.unicodeScalars.count <= 500 else { return nil }
            return ChatSuggestion(title: text, message: message)
        }
    }
}

public struct ChatMessage: Identifiable, Sendable {
    public let id: String
    public let fromUser: Bool
    public internal(set) var text: String
    public internal(set) var cards: [ChatCard] = []
    public internal(set) var aiLabel = ""
    public internal(set) var stopped = false
    /// 只挂在本机消息下方，不进服务端会话正文、上下文、反馈或举报。
    public internal(set) var purchaseNotices: [AgentProductNotice] = []

    init(id: String, fromUser: Bool, text: String) {
        self.id = id
        self.fromUser = fromUser
        self.text = fromUser ? text : AgentPlainText.clean(text)
    }

    init?(history: [String: Any]) {
        guard let id = history["message_id"] as? String,
              let role = history["role"] as? String, ["user", "assistant"].contains(role) else { return nil }
        self.init(id: id, fromUser: role == "user", text: history["text"] as? String ?? "")
        if !fromUser {
            cards = (history["cards"] as? [[String: Any]] ?? []).compactMap(ChatCard.init)
            stopped = history["finish_reason"] as? String == "cancelled"
        }
    }
}

import Foundation
import Generated

/// 商品卡、提示卡以外的卡片（03 §7.4）：订单、收益、登录 / 绑手机、客服、页面引导。
/// 字段不全、取值不认识时为 nil，整卡只显示服务端降级文案，不猜。
/// 找回草稿卡（2026-12-18 起不做订单找回）、规则摘录卡、平台授权卡没有对应版式，同样走降级文案。
public enum AgentInfoCard: Hashable, Sendable {
    case order(AgentOrderInfo)
    case login, bindPhone
    case service
    /// 只会是包内路由表标了 agent_guide 的路由（BR-AI-01 细则「页面引导」）。
    case guide(route: String, textKey: String)
    /// nil：历史对话里的收益卡，服务端不留存金额，本机也不补。
    case earnings(AgentEarningsInfo?)

    init?(type: String, data: [String: Any]) {
        let card: AgentInfoCard? = switch type {
        case "order_status": AgentOrderInfo(data).map(AgentInfoCard.order)
        case "auth_required": Self.authorization(data)
        case "handoff": Self.text(data["entry"]) != nil && Self.text(data["summary"]) != nil ? .service : nil
        case "page_guide": Self.guide(data)
        case "earnings_summary": Self.earnings(data)
        default: nil
        }
        guard let card else { return nil }
        self = card
    }

    private static func authorization(_ data: [String: Any]) -> AgentInfoCard? {
        guard data["resume_link_id"] is NSNull else { return nil }
        return switch data["reason"] as? String {
        case "login": .login
        case "bind_phone": .bindPhone
        default: nil
        }
    }

    /// BR-ID-10 只记录禁用路由或夹带参数。未知字符串可能是链接、用户输入，不能当成路由名上报。
    static func blockedGuide(type: String, data: [String: Any]) -> String? {
        guard type == "page_guide", let route = data["route"] as? String,
              let spec = Routes.spec(route), !spec.debugOnly,
              !spec.agentGuide || !Set(data.keys).isSubset(of: ["route", "text_key"]) else { return nil }
        return spec.name
    }

    /// 多带任何字段都按不认识处理：引导卡不带链接、参数和数字。
    private static func guide(_ data: [String: Any]) -> AgentInfoCard? {
        guard Set(data.keys) == ["route", "text_key"], let route = text(data["route"]),
              Routes.spec(route)?.agentGuide == true,
              data["text_key"] as? String == "agent.guide." + route else { return nil }
        return .guide(route: route, textKey: "agent.guide." + route)
    }

    private static func earnings(_ data: [String: Any]) -> AgentInfoCard? {
        guard earningsActions(data["actions"]), date(data["as_of"]) != nil else { return nil }
        if Set(data.keys) == ["as_of", "actions"] {
            return .earnings(nil)
        }
        return AgentEarningsInfo(data).map { .earnings($0) }
    }

    static func text(_ value: Any?) -> String? {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) {
            return date
        }
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: text)
    }

    static func nullable(_ value: Any?) -> Bool {
        value is NSNull || value is String
    }

    /// 收益卡只有这两个按钮，顺序固定；按钮去哪由本机写死，不跟着下发内容走。
    private static func earningsActions(_ value: Any?) -> Bool {
        let routes = (value as? [[String: Any]])?.map { $0["route"] as? String }
        return routes == ["Wallet", "WithdrawRecords"]
    }
}

/// 订单卡：字段同契约 card_order_status，没有订单号、实付和下单时间。
public struct AgentOrderInfo: Hashable, Sendable {
    public let orderID: String
    public let platform: String
    public let title: String?
    public let isOtherProduct: Bool
    public let status: String
    public let reason: String?
    public let rebateFen: Int64?
    public let creditPeriod: String?

    init?(_ data: [String: Any]) {
        guard let id = AgentInfoCard.text(data["order_id"]), let platform = AgentInfoCard.text(data["platform"]),
              let status = AgentInfoCard.text(data["display_status"]),
              let other = data["is_other_product"] as? NSNumber, CFGetTypeID(other) == CFBooleanGetTypeID(),
              ["title", "reason", "expected_credit_period"].allSatisfy({ AgentInfoCard.nullable(data[$0]) }),
              data["est_rebate_fen"] is NSNull || AgentCardValidation.integer(data["est_rebate_fen"]) != nil
        else { return nil }
        orderID = id
        self.platform = platform
        title = AgentInfoCard.text(data["title"])
        isOtherProduct = other.boolValue
        self.status = status
        reason = AgentInfoCard.text(data["reason"])
        rebateFen = AgentCardValidation.integer(data["est_rebate_fen"])
        creditPeriod = AgentInfoCard.text(data["expected_credit_period"])
    }
}

/// 收益卡：金额只取服务端字段，本机不相加、不缓存（BR-AI-04、BR-FUND-18）。
public struct AgentEarningsInfo: Hashable, Sendable {
    public struct Withdrawal: Hashable, Sendable {
        public let titleKey: String
        public let amountFen: Int64
    }

    public let asOf: Date
    public let withdrawableFen: Int64
    public let estimatedFen: Int64
    public let nextPeriod: String?
    public let overdue: Bool
    public let withdrawal: Withdrawal?

    init?(_ data: [String: Any]) {
        guard let asOf = AgentInfoCard.date(data["as_of"]),
              let withdrawable = AgentCardValidation.integer(data["withdrawable_fen"]), withdrawable >= 0,
              let estimated = AgentCardValidation.integer(data["estimated_total_fen"]), estimated >= 0,
              let overdue = data["credit_overdue"] as? NSNumber, CFGetTypeID(overdue) == CFBooleanGetTypeID(),
              AgentInfoCard.nullable(data["next_credit_period"]) else { return nil }
        if data["latest_withdrawal"] is NSNull {
            withdrawal = nil
        } else {
            guard let latest = data["latest_withdrawal"] as? [String: Any],
                  let key = AgentInfoCard.text(latest["title_key"]),
                  let amount = AgentCardValidation.integer(latest["amount_fen"]), amount >= 0 else { return nil }
            withdrawal = Withdrawal(titleKey: key, amountFen: amount)
        }
        self.asOf = asOf
        withdrawableFen = withdrawable
        estimatedFen = estimated
        nextPeriod = AgentInfoCard.text(data["next_credit_period"])
        self.overdue = overdue.boolValue
    }
}

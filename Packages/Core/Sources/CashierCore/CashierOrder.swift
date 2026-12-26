import Foundation
import Generated

/// 仅保存订单显示需要的信息。编号为 pay_order_id，不能假造响应中没有的商户单号。
public struct CashierOrder: Sendable, Equatable {
    public let id: String
    public let channel: PayChannel
    public let amountFen: Int64
    public let refundedFen: Int64
    public let status: PayOrderStatus
    public let expires: Date
    public let paid: Date?
    public let closed: Date?

    init?(_ object: [String: Any], quote: CashierQuote, matching id: String? = nil) {
        guard let orderID = object["pay_order_id"] as? String,
              Self.validID(orderID), id == nil || orderID == id,
              object["biz_type"] as? String == quote.type,
              object["biz_ref"] as? String == quote.reference,
              let raw = object["pay_channel"] as? String,
              let channel = PayChannel(rawValue: raw), channel != .unknown,
              let amount = Self.fen(object["amount_fen"]), amount == quote.amountFen,
              let refunds = Self.fen(object["refunded_fen"]), (0...amount).contains(refunds),
              let state = object["status"] as? String, let status = PayOrderStatus(rawValue: state),
              let created = Self.date(object["created_at"]), let expires = Self.date(object["expire_at"]),
              expires > created else { return nil }
        let paid = Self.date(object["paid_at"])
        let closed = Self.date(object["closed_at"])
        let unpaid = object["paid_at"] is NSNull
        let unclosed = object["closed_at"] is NSNull
        switch status {
        case .pending: guard unpaid, unclosed, refunds == 0 else { return nil }
        case .closed: guard unpaid, closed != nil, refunds == 0 else { return nil }
        case .paid: guard paid != nil, unclosed else { return nil }
        case .unknown: return nil
        }
        self.id = orderID
        self.channel = channel
        amountFen = amount
        refundedFen = refunds
        self.status = status
        self.expires = expires
        self.paid = paid
        self.closed = closed
    }

    static func validID(_ id: String) -> Bool {
        guard id.utf8.count == 36, let uuid = UUID(uuidString: id)?.uuid else { return false }
        return uuid.6 >> 4 == 7 && uuid.8 >> 6 == 2
    }

    static func object(_ data: Data?) -> [String: Any]? {
        guard let data else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func date(_ raw: Any?) -> Date? {
        guard let value = raw as? String else { return nil }
        let reader = ISO8601DateFormatter()
        if let date = reader.date(from: value) {
            return date
        }
        reader.formatOptions.insert(.withFractionalSeconds)
        return reader.date(from: value)
    }

    private static func fen(_ raw: Any?) -> Int64? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(number) else { return nil }
        return Int64(number.stringValue)
    }
}

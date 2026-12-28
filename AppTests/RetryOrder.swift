import Foundation
import OrderCore
import XCTest

/// 两页用同一份 visualOrders 详情。生成列表时只取 OrderSummary 已定义的字段。
@MainActor
struct RetryOrder {
    enum Kind {
        case own, shared, settled, reversed
    }

    let id: String
    let scope: String
    let missing: [String: Any]
    let complete: [String: Any]
    let wanted: OrderDetail

    var card: String {
        "order.card." + id
    }

    var summaryID: String {
        scope == "share" ? "order.maskedNumber" : "order.number"
    }

    var path: String {
        "/v1/orders/" + id
    }

    init(_ kind: Kind = .own) throws {
        let name = switch kind {
        case .own: "detail_estimated"
        case .shared: "detail_share"
        case .settled: "detail_settled"
        case .reversed: "detail_clawed_back"
        }
        var data = try OrderVisualData.detail(name)
        data["image_url"] = NSNull()
        if kind == .own {
            data["title"] = "本机水杯样例"
        }
        id = try XCTUnwrap(data["order_id"] as? String)
        scope = kind == .shared ? "share" : "self"
        complete = data
        wanted = try XCTUnwrap(OrderJSON.detail(data))
        data["pay_amount_fen"] = NSNull()
        switch kind {
        case .own, .shared: data["est_rebate_fen"] = NSNull()
        case .settled: data["actual_fen"] = NSNull()
        case .reversed: data["clawback_fen"] = NSNull()
        }
        missing = data
        XCTAssertNotNil(OrderJSON.detail(data))
    }

    static func json(_ data: [String: Any]) throws -> String {
        let bytes = try JSONSerialization.data(withJSONObject: data)
        return try XCTUnwrap(String(data: bytes, encoding: .utf8))
    }

    private func projection(_ source: [String: Any]) -> [String: Any] {
        let allowed = [
            "order_id", "platform", "title", "image_url", "quantity", "order_no", "masked_order_no",
            "pay_amount_fen", "est_rebate_fen", "display_status", "reason", "paid_at", "is_other_product",
            "is_price_compare",
        ]
        return source.filter { allowed.contains($0.key) }
    }

    func listJSON(target: [String: Any]? = nil) throws -> String {
        let row = projection(target ?? missing)
        var neighbor = projection(complete)
        neighbor["order_id"] = id + "2"
        if scope == "share" {
            neighbor["masked_order_no"] = "3789****28"
        } else {
            neighbor["order_no"] = "305678901237"
            neighbor["title"] = "另一笔本机水杯样例"
        }
        neighbor["est_rebate_fen"] = 145
        let data: [String: Any] = [
            "items": [row, neighbor], "next_cursor": NSNull(), "earliest_visible_date": "2026-01-01",
            "claim_entry_pinned": false,
        ]
        let page = try XCTUnwrap(OrderJSON.listData(data))
        XCTAssertEqual(page.items.count, 2)
        return try Self.json(data)
    }

    /// 同一单的回包中还有其他变化。局部重取不得用这些内容覆盖进页时看到的状态、标题、说明或时间线。
    func repair() throws -> WalletStubProtocol.Reply {
        var data = complete
        if scope == "self" {
            data["title"] = "不得替换原商品资料"
        }
        data["quantity"] = 9
        data["timeline"] = []
        data["expected_credit_period"] = "2031-08"
        return try reply(data)
    }

    func reply(_ data: [String: Any]) throws -> WalletStubProtocol.Reply {
        XCTAssertNotNil(OrderJSON.detail(data))
        return try .envelope(code: 0, data: Self.json(data), headers: [:])
    }
}

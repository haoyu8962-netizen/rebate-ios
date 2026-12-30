import Foundation
@testable import OrderCore
import XCTest

/// 列表行的 is_price_compare（openapi OrderSummary 可选 boolean | null；BR-TEXT-02「比价订单标识」）：解析后写回不丢、不改义。
/// 只经 `OrderJSON` 的报文进出核对，不引用模型属性名。
final class OrderListPriceCompareTests: XCTestCase {
    private struct Case {
        let name: String
        let flag: Any?
        let expected: Bool?
    }

    private static let key = "is_price_compare"

    private func row(_ flag: Any?) -> [String: Any] {
        var object: [String: Any] = [
            "order_id": "o-1", "platform": "taobao", "display_status": "PAID", "order_no": "3700001234",
            "pay_amount_fen": 4560, "est_rebate_fen": 234, "title": "样例商品",
        ]
        object[Self.key] = flag
        return object
    }

    /// 经真实 JSON 字节走一趟（同落盘），避免只在内存字典里成立。
    private func bytes(_ object: [String: Any]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: object)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testRowFlagSurvivesCacheEncoding() throws {
        let cases = [
            Case(name: "true", flag: true, expected: true), Case(name: "false", flag: false, expected: false),
            Case(name: "null", flag: NSNull(), expected: nil), Case(name: "missing", flag: nil, expected: nil),
            // 契约之外的类型不当作 true，也不因此丢掉整行
            Case(name: "数字 1", flag: 1, expected: nil), Case(name: "字符串", flag: "true", expected: nil),
        ]
        for item in cases {
            let list = try XCTUnwrap(OrderJSON.listData(bytes(["items": [row(item.flag)]])), item.name)
            XCTAssertEqual(list.dropped, 0, "\(item.name)：不丢行")
            let first = try XCTUnwrap(list.items.first, item.name)
            let saved = try bytes(OrderJSON.encode(list))
            let encoded = try XCTUnwrap((saved["items"] as? [[String: Any]])?.first, item.name)
            XCTAssertEqual(encoded[Self.key] as? Bool, item.expected, "\(item.name)：落盘值")
            XCTAssertEqual(OrderJSON.listData(saved)?.items.first, first, "\(item.name)：读回与写入前相等")
        }
    }

    /// 标识不是状态：同一行只差这个字段时，状态、金额格与单号的判定都相同。
    func testFlagDoesNotChangeStatusAmountsOrNumber() throws {
        let plain = try XCTUnwrap(OrderJSON.summary(row(false)))
        let compare = try XCTUnwrap(OrderJSON.summary(row(true)))
        XCTAssertNotEqual(plain, compare, "列表行要带上这个字段")
        XCTAssertEqual(plain.displayStatus, compare.displayStatus)
        XCTAssertEqual(plain.payAmountFen, compare.payAmountFen)
        XCTAssertEqual(plain.estRebateFen, compare.estRebateFen)
        XCTAssertEqual(OrderNumberDisplay.view(plain).text, OrderNumberDisplay.view(compare).text)
    }
}

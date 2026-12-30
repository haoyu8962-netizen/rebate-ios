import CouliNetwork
import Foundation
import ProductSearch
import XCTest

/// 只记录调用、由测试决定何时回应的假接口。故意不理会取消，用来模拟已经写出、迟到的响应。
final class FeedbackApi: SearchApi, @unchecked Sendable {
    struct Sent {
        let call: ApiCall
        let expected: RequestOwnership?
        let isValid: @Sendable () -> Bool
    }

    private let lock = NSLock()
    private var recorded: [Sent] = []
    private var waiting: [Int: CheckedContinuation<ApiResult, Never>] = [:]

    var sent: [Sent] {
        lock.withLock { recorded }
    }

    func send(_ call: ApiCall, isValid: @escaping @Sendable () -> Bool) async -> ApiResult {
        await send(call, isValid: isValid, expected: nil)
    }

    func send(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, expected: RequestOwnership?
    ) async -> ApiResult {
        await withCheckedContinuation { continuation in
            lock.withLock {
                waiting[recorded.count] = continuation
                recorded.append(Sent(call: call, expected: expected, isValid: isValid))
            }
        }
    }

    /// 回应第 `index` 次调用（从 0 起）。
    func answer(_ index: Int, with result: ApiResult) {
        lock.withLock { waiting.removeValue(forKey: index) }?.resume(returning: result)
    }

    /// 用例结束时放掉没有回应的调用，不留悬挂的 continuation。
    func drain() {
        let rest = lock.withLock {
            defer { waiting = [:] }
            return Array(waiting.values)
        }
        rest.forEach { $0.resume(returning: .localReject(reason: LocalRejectReason.callCancelled)) }
    }
}

enum FeedbackFixtures {
    static let productKey = "tb:milk"
    static let quotedAt = "2026-10-02T09:30:00+08:00"
    static let success = ApiResult.success(
        data: Data("{\"feedback_id\":\"0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5b10\"}".utf8),
        traceId: SearchFixtures.trace, idempotencyKey: nil
    )

    /// 经 JSON 解析得到的详情卡，数字与 null 的类型和生产一致。`changes` 的值是 JSON 片段，nil 表示删掉这个字段。
    static func product(_ changes: [String: String?] = [:]) -> [String: Any] {
        var fields: [String: String] = [
            "product_key": "\"\(productKey)\"", "platform": "\"taobao\"", "item_ref": "\"ref+/=.签名\"",
            "link_id": "\"link-1\"", "title": "\"t\"", "price_fen": "3990", "coupon_fen": "1000",
            "final_price_fen": "2990", "est_net_price_fen": "2721", "rebate_min_fen": "269", "rebate_max_fen": "269",
            "rebate_basis": "\"normal\"", "quoted_at": "\"\(quotedAt)\"", "availability": "\"ok\"",
        ]
        for (key, value) in changes {
            fields[key] = value
        }
        let text = "{" + fields.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ",") + "}"
        return object(text)
    }

    static func object(_ text: String?) -> [String: Any] {
        let value = try? JSONSerialization.jsonObject(with: Data((text ?? "").utf8))
        return value as? [String: Any] ?? [:]
    }

    static func failure(
        _ code: Int, kind: ErrorEffectKind = .toast, disableMillis: Int64? = nil
    ) -> ApiResult {
        .failure(
            code: code, msg: "", data: nil, traceId: SearchFixtures.trace,
            effect: ErrorEffect(code: code, kind: kind, disableMillis: disableMillis), idempotencyKey: nil
        )
    }

    static func transport(_ kind: String) -> ApiResult {
        .transportFailure(kind: kind, httpStatus: nil, idempotencyKey: nil, pendingKeyUnknown: false)
    }
}

/// 真正的 JSON 整数；布尔、小数、字符串都不算。
func feedbackInteger(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(number) else { return nil }
    return number.int64Value
}

/// 契约 ProductFeedbackRequest：必填齐全、没有未定义字段、逐个字段核类型。
func assertFeedbackContract(_ call: ApiCall, file: StaticString = #filePath, line: UInt = #line) {
    let body = FeedbackFixtures.object(call.body)
    let required: Set = [
        "platform", "link_id", "shown_final_price_fen", "shown_rebate_fen", "quoted_at", "reason",
    ]
    let keys = Set(body.keys)
    XCTAssertEqual(call.operationId, "submitProductFeedback", file: file, line: line)
    XCTAssertEqual(required.subtracting(keys), [], "缺必填字段", file: file, line: line)
    XCTAssertEqual(keys.subtracting(required.union(["item_ref", "note"])), [], "有未定义字段", file: file, line: line)
    for key in ["platform", "link_id", "quoted_at", "reason"] {
        XCTAssertFalse((body[key] as? String ?? "").isEmpty, key, file: file, line: line)
    }
    XCTAssertTrue(
        ["price", "rebate", "info", "other"].contains(body["reason"] as? String ?? ""),
        file: file,
        line: line
    )
    XCTAssertGreaterThanOrEqual(feedbackInteger(body["shown_final_price_fen"]) ?? -1, 0, file: file, line: line)
    if !(body["shown_rebate_fen"] is NSNull) {
        XCTAssertGreaterThanOrEqual(feedbackInteger(body["shown_rebate_fen"]) ?? -1, 0, file: file, line: line)
    }
    if let ref = body["item_ref"] {
        // item_ref 可省略，但契约不允许 null 或空串
        XCTAssertFalse((ref as? String ?? "").isEmpty, "item_ref", file: file, line: line)
    }
    if let note = body["note"], !(note is NSNull) {
        XCTAssertLessThanOrEqual((note as? String)?.unicodeScalars.count ?? .max, 100, "note", file: file, line: line)
    }
    let key = call.idempotencyKey ?? ""
    XCTAssertNotNil(key.range(of: "^[A-Za-z0-9_-]{8,64}$", options: .regularExpression), "幂等键", file: file, line: line)
}

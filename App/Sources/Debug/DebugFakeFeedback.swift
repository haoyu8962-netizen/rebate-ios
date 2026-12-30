#if DEBUG
import CouliNetwork
import Foundation

/// 只在本机假服务验证请求形状。备注不写入磁盘，不回显输入。
final class DebugFakeFeedback: @unchecked Sendable {
    private static let shared = DebugFakeFeedback()
    private let lock = NSLock()
    private var offlineOnce = true
    private var firstKey: String?

    static func overrideFlags(_ features: inout [String: Any]) {
        guard ProcessInfo.processInfo.arguments.contains("-CouliFeedbackOff") else { return }
        var flags = features["flags"] as? [String: Any] ?? [:]
        flags["product_feedback"] = false
        features["flags"] = flags
    }

    static func reply(_ request: URLRequest, body: [String: Any]) -> DebugFakeOrders.Reply? {
        guard let path = request.url?.path, path.hasPrefix("/v1/products/"), path.hasSuffix("/feedback") else {
            return nil
        }
        guard request.httpMethod == "POST",
              let key = request.value(forHTTPHeaderField: HeaderNames.idempotencyKey), !key.isEmpty,
              HeaderNames.signature.allSatisfy({ request.value(forHTTPHeaderField: $0)?.isEmpty == false }),
              body["reason"] is String, body["link_id"] is String, body["shown_final_price_fen"] is NSNumber,
              body["shown_rebate_fen"] != nil, body["quoted_at"] is String,
              (body["note"] as? String ?? "").unicodeScalars.count <= 100 else {
            return .answer(code: 20001, data: "{}", headers: [:], delay: 0.2)
        }
        if ProcessInfo.processInfo.arguments.contains("-CouliFeedbackOfflineOnce") {
            return shared.afterInterruption(key)
        }
        return success()
    }

    private func afterInterruption(_ key: String) -> DebugFakeOrders.Reply {
        lock.withLock {
            if offlineOnce {
                offlineOnce = false
                firstKey = key
                return .offline
            }
            guard key == firstKey else { return .answer(code: 20001, data: "{}", headers: [:], delay: 0.2) }
            return Self.success()
        }
    }

    private static func success() -> DebugFakeOrders.Reply {
        .answer(code: 0, data: #"{"feedback_id":"0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5b10"}"#, headers: [:], delay: 0.3)
    }
}
#endif

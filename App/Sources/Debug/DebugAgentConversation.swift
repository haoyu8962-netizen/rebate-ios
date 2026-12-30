#if DEBUG
import Foundation

/// 仅在本机假服务配合 UI 测试使用，不发外网，不保留或回显输入。每次进程重启都会重置同意记录。
final class DebugAgentConversation: @unchecked Sendable {
    enum Reply {
        case json(Int, String)
        case stream([Data])
    }

    static let shared = DebugAgentConversation(
        mode: ProcessInfo.processInfo.environment["COULI_TEST_AGENT_CONVERSATION"]
    )

    private let lock = NSLock()
    private let active: Bool
    private let expectsProduct: Bool
    private var accepted: Bool
    private var current: String?
    private var messages = Set<String>()
    private var reported = Set<String>()
    private let invalid = Reply.json(20001, "{}")

    init(mode: String?) {
        expectsProduct = mode == "product"
        active = mode == "first" || mode == "existing" || expectsProduct
        accepted = mode == "existing"
    }

    func answer(_ method: String, path: String, body: [String: Any]) -> Reply? {
        guard active else { return nil }
        return lock.withLock {
            if method == "POST", path == "/v1/consents", body["type"] as? String == "ai_third_party" {
                return consent(body)
            }
            guard path.hasPrefix("/v1/agent/") else { return nil }
            guard accepted else { return .json(10004, #"{"consent_type":"ai_third_party"}"#) }
            if method == "GET", path == "/v1/agent/sessions/current" {
                return .json(0, #"{"session":null}"#)
            }
            guard method == "POST" else { return invalid }
            if path == "/v1/agent/sessions" {
                let id = identifier()
                current = id
                return .json(0, #"{"session_id":"\#(id)"}"#)
            }
            if let current, path == "/v1/agent/sessions/\(current)/messages" {
                return send(body, session: current)
            }
            return respond(path, body: body)
        }
    }

    private func consent(_ body: [String: Any]) -> Reply {
        guard let choice = body["accepted"] as? Bool, body["version"] as? Int == 1,
              body["client_at"] is String,
              !choice || body["channel"] as? String == "agent_sheet" else { return invalid }
        accepted = choice
        if !choice {
            current = nil
            messages.removeAll()
            reported.removeAll()
        }
        return .json(0, "{}")
    }

    private func respond(_ path: String, body: [String: Any]) -> Reply {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 5, parts.prefix(3) == ["v1", "agent", "messages"],
              messages.contains(parts[3]) else { return invalid }
        if parts.last == "feedback", let value = body["feedback"] as? String, ["up", "down"].contains(value) {
            return .json(0, "{}")
        }
        guard parts.last == "report", let reason = body["reason"] as? String,
              (1...200).contains(reason.unicodeScalars.count),
              reported.insert(parts[3]).inserted else { return invalid }
        return .json(0, "{}")
    }

    private func identifier() -> String {
        UUID().uuidString.lowercased()
    }

    private func send(_ body: [String: Any], session: String) -> Reply {
        guard let raw = body["client_msg_id"] as? String, UUID(uuidString: raw) != nil,
              let text = body["text"] as? String, (1...500).contains(text.unicodeScalars.count) else { return invalid }
        // 从真实搜索路径带入的测试商品，只接受指定的商品标识。不接受搜索词或商品正文作为上下文。
        if expectsProduct, body["context"] as? [String: String] != ["product_key": "tb:milk"] {
            return invalid
        }
        let message = identifier()
        messages.insert(message)
        return .stream([
            frame(1, "meta", [
                "session_id": session, "run_id": identifier(), "message_id": message,
                "prompt_version": "local-v1", "model_label": "本机演示", "ai_label": "内容由 AI 生成",
            ]),
            frame(2, "text.delta", ["seq": 2, "delta": "你可以在订单页"]),
            frame(3, "text.delta", ["seq": 3, "delta": "查看订单进度。"]),
            frame(4, "card", [
                "seq": 4, "type": "page_guide", "card_id": identifier(), "schema_version": 1,
                "data": ["route": "OrderList", "text_key": "agent.guide.OrderList"],
                "fallback_text": "请前往订单页查看。",
            ]),
            frame(5, "done", ["finish_reason": "stop", "quota_left": 23]),
        ])
    }

    private func frame(_ id: Int, _ event: String, _ body: [String: Any]) -> Data {
        var data = Data("id: \(id)\nevent: \(event)\ndata: ".utf8)
        if let json = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys) {
            data.append(json)
        }
        data.append(Data("\n\n".utf8))
        return data
    }
}
#endif

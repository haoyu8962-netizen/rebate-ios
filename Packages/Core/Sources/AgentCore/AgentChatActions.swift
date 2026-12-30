import CouliNetwork
import Foundation

public extension AgentChatController {
    /// 同一会话的不同轮次可以出现相同商品，回写只属于用户点下的那一次展示。
    func replaceProduct(_ instance: UUID, transform: ([String: Any]) -> [String: Any]) {
        guard !invalid else { return }
        for message in messages.indices {
            for card in messages[message].cards.indices {
                let items = messages[message].cards[card].products
                guard let index = items.firstIndex(where: { $0.instance == instance }) else { continue }
                let original = items[index].fields
                guard productSession?.stop(original) == nil else { return }
                var value = transform(original)
                guard let key = original["product_key"] as? String, value["product_key"] as? String == key,
                      let platform = original["platform"] as? String,
                      value["platform"] as? String == platform else { return }
                value["card_id"] = items[index].id
                guard var updated = ChatProduct(value) else { return }
                updated.instance = instance
                updated.noticeInstance = items[index].noticeInstance
                messages[message].cards[card].products[index] = updated
                return
            }
        }
    }

    func feedback(message: String, positive: Bool) async {
        guard feedbackStatus[message] != positive else { return }
        if await respond(message, operation: "setAgentMessageFeedback",
                         fields: ["feedback": positive ? "up" : "down"]) {
            feedbackStatus[message] = positive
        }
    }

    func report(message: String, reason: String) async {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty, !reported.contains(message) else { return }
        guard reason.unicodeScalars.count <= 200 else {
            problem = "agent.report.too_long"
            return
        }
        if await respond(message, operation: "reportAgentMessage", fields: ["reason": reason]) {
            reported.insert(message)
        }
    }

    private func respond(_ id: String, operation: String, fields: [String: String]) async -> Bool {
        guard canStart, !expired, messages.contains(where: { $0.id == id && !$0.fromUser }),
              let body = Self.encode(fields), inFlightActions.insert(id).inserted else { return false }
        let epoch = generation
        let response = await remote.request(ApiCall(
            operationId: operation, pathParams: ["message_id": id], body: body
        ))
        inFlightActions.remove(id)
        guard current(epoch) else { return false }
        if case .success = response {
            return true
        }
        problem = "agent.action_failed"
        return false
    }
}

import CouliNetwork
import Foundation

public extension AgentChatController {
    func open() async {
        if let opening {
            await opening.value
            return
        }
        guard canStart, !opened, !awaitingPermission else { return }
        let epoch = generation
        busy = true
        // 页面切换会取消 SwiftUI 的 .task。首次恢复由控制器持有，重进时共用同一趟请求。
        let task = Task { [weak self] in
            guard let self, current(epoch) else { return }
            await restore(epoch: epoch)
            if generation == epoch {
                busy = false
                opening = nil
            }
        }
        opening = task
        await task.value
    }

    private func restore(epoch: Int) async {
        let result = await remote.request(ApiCall(operationId: "getCurrentAgentSession"))
        guard current(epoch) else { return }
        guard case let .success(data, _, _) = result,
              let value = Self.dictionary(data), let current = value["session"] else {
            rejected(result, interactive: false)
            return
        }
        if current is NSNull {
            opened = true
            problem = nil
            return
        }
        guard let id = (current as? [String: Any])?["session_id"] as? String, !id.isEmpty else {
            problem = "agent.action_failed"
            return
        }
        session = id
        await loadPage(session: id, epoch: epoch)
    }

    func refresh(older: Bool = false) async {
        guard canStart else { return }
        guard let session else {
            opened = false
            await open()
            return
        }
        let epoch = generation
        busy = true
        defer {
            if generation == epoch {
                busy = false
            }
        }
        await loadPage(session: session, epoch: epoch, cursor: older ? earlier : nil)
    }

    internal func loadPage(session: String, epoch: Int, cursor: String? = nil) async {
        var query: String?
        if let cursor {
            let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            guard let encoded = cursor.addingPercentEncoding(withAllowedCharacters: safe) else { return }
            query = "cursor=" + encoded
        }
        let result = await remote.request(ApiCall(
            operationId: "listAgentSessionMessages", pathParams: ["id": session], query: query
        ))
        guard current(epoch), self.session == session else { return }
        guard case let .success(data, _, _) = result,
              let history = Self.dictionary(data),
              let items = history["items"] as? [[String: Any]], let expired = history["expired"] as? Bool else {
            rejected(result, interactive: false)
            return
        }
        applyPage(items, history: history, expired: expired, cursor: cursor)
    }

    private func applyPage(
        _ items: [[String: Any]], history: [String: Any], expired: Bool, cursor: String?
    ) {
        let page = items.compactMap(ChatMessage.init(history:))
        guard page.count == items.count, Set(page.map(\.id)).count == items.count else {
            problem = "agent.disconnected"
            return
        }
        self.expired = expired
        if cursor == nil, let recoveryID {
            guard items.contains(where: {
                $0["message_id"] as? String == recoveryID && $0["role"] as? String == "assistant" &&
                    $0["finish_reason"] is String
            }) else {
                if !waitingForReply {
                    problem = "agent.disconnected"
                }
                return
            }
            self.recoveryID = nil
        }
        if cursor != nil {
            let present = Set(messages.map(\.id))
            let added = page.filter { !present.contains($0.id) }
            messages.insert(contentsOf: added, at: 0)
            reportBlockedGuides(in: added)
        } else if !page.isEmpty || messages.isEmpty {
            // 同一会话断流重连：只把已有提示挂回相同消息，不追加伪造的助手消息。
            let retained = Dictionary(messages.map { ($0.id, $0.purchaseNotices) },
                                      uniquingKeysWith: { _, last in last })
            messages = page.map { message in
                var next = message
                next.purchaseNotices = retained[message.id] ?? []
                return next
            }
            discardMissingReadingAnchor()
            reportBlockedGuides(in: page)
            suggestions = []
        }
        earlier = history["next_cursor"] as? String
        if cursor == nil {
            opened = true
            problem = nil
            offerSearch = quotaReset != nil
            searchTerm = nil
        }
    }

    internal func exhausted(_ value: [String: Any]) {
        problem = "error.30502"
        offerSearch = true
        switch value["next"] as? String {
        case "login": quotaAction = "agent.login"
        case "bind_phone": quotaAction = "agent.bind_phone"
        default: quotaAction = nil
        }
        let formatter = ISO8601DateFormatter()
        let source = value["reset_at"] as? String ?? ""
        let plain = formatter.date(from: source)
        formatter.formatOptions.insert(.withFractionalSeconds)
        if let resetAt = plain ?? formatter.date(from: source), resetAt > Date() {
            quotaReset = resetAt
        }
    }

    func refreshQuota() {
        guard let quotaReset, quotaReset <= Date() else { return }
        self.quotaReset = nil
        quotaAction = nil
        if problem == "error.30502" {
            problem = nil
            offerSearch = false
        }
    }
}

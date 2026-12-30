import CouliNetwork
import Foundation

private struct ReplyProgress {
    var sequence = 0
    var messageID: String?
    var runID: String?
    var unknownTypes: Set<String> = []
    var entry: AgentContext?
    var duplicate = false
    var scalars = 0
    var contentFrames = 0
    var raw = ""

    mutating func exceeded(_ frame: AgentFrame, _ data: [String: Any]) -> AgentStreamDiagnostic.Limit? {
        if ["text.delta", "card", "suggestions"].contains(frame.event) {
            contentFrames += 1
        }
        if frame.event == "text.delta", let delta = data["delta"] as? String {
            scalars += delta.unicodeScalars.count
        }
        if scalars > 20_000 {
            return .text
        }
        return contentFrames > 400 ? .frames : nil
    }

    /// 只对协议声明了 seq 且实际发生跳号的帧记录数字。缺字段、重复帧单独按协议处理。
    func gap(in frame: AgentFrame) -> AgentStreamDiagnostic.Issue? {
        guard ["text.delta", "tool.status", "card"].contains(frame.event),
              let object = try? JSONSerialization.jsonObject(with: frame.data) as? [String: Any],
              let value = AgentCardValidation.integer(object["seq"]), let seq = Int(exactly: value),
              seq > sequence + 1 else { return nil }
        return .sequenceGap(expected: sequence + 1, received: seq)
    }
}

extension AgentChatController {
    private enum FrameAction {
        case next, finished, refresh, inProgress
    }

    func receive(_ request: Outgoing, session: String, epoch: Int, afterConsent: Bool) async {
        var reply = ReplyProgress()
        for await delivery in remote.replies(session: session, body: request.body) {
            guard current(epoch) else { return }
            let action = handle(delivery, request: request, session: session, reply: &reply, afterConsent: afterConsent)
            switch action {
            case .next: continue
            case .finished: return
            case .refresh: break
            case .inProgress:
                await recover(session, epoch: epoch, messageID: reply.messageID, inProgress: true)
                return
            }
            break
        }
        await recover(session, epoch: epoch, messageID: reply.messageID)
    }

    private func handle(
        _ delivery: AgentDelivery, request: Outgoing, session: String, reply: inout ReplyProgress, afterConsent: Bool
    ) -> FrameAction {
        switch delivery {
        case let .frame(frame):
            return consume(frame, request: request, session: session, reply: &reply)
        case let .end(result):
            if reply.sequence == 0, case .failure = result {
                rejected(result, interactive: true, afterConsent: afterConsent)
                return .finished
            }
        case .tooLarge:
            diagnose(.frameTooLarge, reply)
        case .malformed: break
        }
        return .refresh
    }

    private func consume(
        _ frame: AgentFrame, request: Outgoing, session: String, reply: inout ReplyProgress
    ) -> FrameAction {
        if frame.id <= reply.sequence {
            return .next
        }
        guard frame.id == reply.sequence + 1 else {
            if let issue = reply.gap(in: frame) {
                diagnose(issue, reply)
            }
            return .refresh
        }
        reply.sequence = frame.id
        if frame.id == 1 {
            guard frame.event == "meta", let value = Self.dictionary(frame.data),
                  accept(value, request: request, session: session, reply: &reply) else { return .refresh }
            return .next
        }
        if reply.duplicate {
            guard frame.event == "done" || frame.event == "error" else { return .next }
            return Self.dictionary(frame.data)?["code"] as? Int == 30506 ? .inProgress : .refresh
        }
        guard ["card", "text.delta", "tool.status", "suggestions", "done", "error", "meta"]
            .contains(frame.event) else {
            let type = AgentStreamDiagnostic.typeName(frame.event)
            if reply.unknownTypes.insert(type).inserted {
                diagnose(.unknownEvent(type), reply)
            }
            return .next
        }
        guard let value = Self.dictionary(frame.data) else { return .refresh }
        return applyFrame(frame, value, reply: &reply)
    }

    private func applyFrame(_ frame: AgentFrame, _ value: [String: Any], reply: inout ReplyProgress) -> FrameAction {
        if frame.event == "done" {
            guard let reason = value["finish_reason"] as? String,
                  let remaining = AgentCardValidation.integer(value["quota_left"]),
                  remaining >= 0 else { return .refresh }
            finish(reason)
            return .finished
        }
        if frame.event == "error" {
            guard let code = value["code"] as? Int, value["msg"] is String,
                  value["retryable"] is Bool, value["fallback"] != nil else { return .refresh }
            // 03 §7.5：以 error 帧结束的情境请求，用户下次手动发送时仍带原入口。
            context = reply.entry
            handleError(code, value)
            return .finished
        }
        if frame.event != "suggestions" {
            guard let seq = AgentCardValidation.integer(value["seq"]), seq > 0 else { return .refresh }
            if seq < frame.id {
                return .next
            }
            guard seq == frame.id else {
                if let received = Int(exactly: seq) {
                    diagnose(.sequenceGap(expected: frame.id, received: received), reply)
                }
                return .refresh
            }
        }
        return applyContent(frame, value, reply: &reply)
    }

    private func applyContent(_ frame: AgentFrame, _ value: [String: Any], reply: inout ReplyProgress) -> FrameAction {
        if let exceeded = reply.exceeded(frame, value) {
            diagnose(.limit(exceeded), reply)
            problem = "agent.limited"
            return .finished
        }
        if append(frame.event, value, reply: &reply) {
            return .next
        }
        if problem == "agent.limited" {
            diagnose(.limit(.cards), reply)
            return .finished
        }
        return .refresh
    }

    private func diagnose(_ issue: AgentStreamDiagnostic.Issue, _ reply: ReplyProgress) {
        onStreamDiagnostic?(AgentStreamDiagnostic(runID: reply.runID, messageID: reply.messageID, issue: issue))
    }

    private func accept(
        _ value: [String: Any], request: Outgoing, session: String, reply: inout ReplyProgress
    ) -> Bool {
        guard value["session_id"] as? String == session,
              let run = value["run_id"] as? String, !run.isEmpty,
              let messageID = value["message_id"] as? String, !messageID.isEmpty,
              let label = value["ai_label"] as? String, !label.isEmpty,
              let model = value["model_label"] as? String, !model.isEmpty,
              let version = value["prompt_version"] as? String, !version.isEmpty,
              value["duplicate"] == nil || value["duplicate"] is Bool else { return false }
        reply.messageID = messageID
        reply.runID = run
        reply.duplicate = value["duplicate"] as? Bool == true
        pending = nil
        draft = ""
        reply.entry = context
        context = nil
        guard !reply.duplicate else { return true }
        runID = run
        messages.append(ChatMessage(id: request.id, fromUser: true, text: request.text))
        var answer = ChatMessage(id: messageID, fromUser: false, text: "")
        answer.aiLabel = label
        messages.append(answer)
        return true
    }

    private func append(_ event: String, _ value: [String: Any], reply: inout ReplyProgress) -> Bool {
        guard let index = messages.indices.last, !messages[index].fromUser else { return false }
        switch event {
        case "suggestions":
            guard value["items"] is [[String: Any]] else { return false }
            suggestions = ChatSuggestion.list(value["items"])
        case "text.delta":
            guard let delta = value["delta"] as? String, !delta.isEmpty else { return false }
            // 整段匹配，防止网址或口令在两个网络块或两个 delta 之间断开。
            reply.raw += delta
            messages[index].text = AgentPlainText.clean(reply.raw)
            toolStatus = nil
        case "card": return appendCard(value, index: index)
        case "tool.status":
            return updateToolProgress(value)
        default: return false
        }
        return true
    }

    private func updateToolProgress(_ value: [String: Any]) -> Bool {
        guard let phase = value["phase"] as? String, ["start", "end", "failed"].contains(phase),
              let tool = value["tool"] as? String, !tool.isEmpty,
              let display = value["display_text"] as? String, !display.isEmpty else { return false }
        if phase == "start" {
            toolStatus = AgentPlainText.clean(display)
        } else {
            // BR-AI 单轮最多调用四次。下一个工具开始不应挤掉用户还在回看的已完成行。
            if readingOffset != nil, toolStatus != nil, deferredToolStatuses.count < 4 {
                deferredToolStatuses.append(AgentPlainText.clean(display))
            }
            toolStatus = nil
        }
        return true
    }

    private func appendCard(_ value: [String: Any], index: Int) -> Bool {
        guard let id = value["card_id"] as? String else { return false }
        if messages[index].cards.contains(where: { $0.id == id }) {
            return true
        }
        guard messages[index].cards.count < 12 else {
            problem = "agent.limited"
            return false
        }
        guard let card = ChatCard(value) else { return false }
        messages[index].cards.append(liveCard(card))
        reportBlockedGuide(card, message: messages[index].id)
        toolStatus = nil
        return true
    }

    private func finish(_ reason: String) {
        switch reason {
        case "cancelled": messages[messages.count - 1].stopped = true
        case "timeout": problem = "agent.timeout"
        case "limit": problem = "agent.limited"
        case "error": problem = "agent.action_failed"
        default: break
        }
    }

    private func handleError(_ code: Int, _ value: [String: Any]) {
        if value["fallback"] as? String == "search_page" {
            offerSearch = true
            if let term = value["fallback_q"] as? String, !term.isEmpty, term.unicodeScalars.count <= 100,
               AgentPlainText.clean(term) == term {
                searchTerm = term
            }
        }
        switch code {
        case 50302, 30503, 30506: problem = "error.\(code)"
        case 30502: exhausted(value)
        default: problem = "agent.action_failed"
        }
    }

    private func recover(_ session: String, epoch: Int, messageID: String?, inProgress: Bool = false) async {
        guard current(epoch) else { return }
        remote.cancelReply()
        recoveryID = messageID
        problem = inProgress ? "error.30506" : "agent.disconnected"
        toolStatus = nil
        runID = nil
        await loadPage(session: session, epoch: epoch)
    }
}

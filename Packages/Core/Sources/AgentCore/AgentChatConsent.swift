import CouliNetwork
import Foundation

/// AI 单独同意（BR-ID-14、BR-AI-13）：首次进入就弹；拒绝或没登记上，只留说明与【重新同意】。
public extension AgentChatController {
    internal func requestPermission() {
        awaitingPermission = true
        guard availability.consentVersion != nil else {
            problem = "agent.unavailable_hint"
            return
        }
        needsConsent = true
    }

    /// 【重新同意】：只是再打开同意弹窗，勾选并点同意后才登记。
    func askConsentAgain() {
        guard consentDeclined, canStart else { return }
        problem = nil
        requestPermission()
    }

    func answerConsent(_ accepted: Bool) async {
        guard needsConsent, !busy, !invalid, let version = availability.consentVersion else { return }
        needsConsent = false
        guard accepted else {
            pending = nil
            consentDeclined = true
            return
        }
        // 进页就弹出的同意没有待发内容，登记后只恢复对话，不替用户发送。
        let outgoing = pending
        let epoch = generation
        guard let body = Self.encode([
            "type": "ai_third_party", "version": version, "accepted": true,
            "channel": "agent_sheet", "client_at": ISO8601DateFormatter().string(from: Date()),
        ]) else { return }
        busy = true
        let result = await remote.request(ApiCall(operationId: "recordConsent", body: body))
        guard generation == epoch else { return }
        busy = false
        guard current(epoch) else { return }
        guard case .success = result else {
            problem = "agent.action_failed"
            consentDeclined = true
            return
        }
        awaitingPermission = false
        consentDeclined = false
        problem = nil
        if !opened {
            settlingConsent = true
            await open()
            settlingConsent = false
        }
        guard let outgoing, current(epoch), opened, !expired, pending?.id == outgoing.id else { return }
        await start(outgoing, afterConsent: true)
    }

    /// 用户在隐私中心撤回了同意（BR-AI-13）：立刻停止生成、清空页面上的对话，只留说明与【重新同意】。
    /// 重新同意后按服务端历史恢复未过期的对话。
    func consentWithdrawn() {
        guard !invalid, !unavailable else { return }
        reset()
        opened = false
        awaitingPermission = true
        consentDeclined = true
    }

    internal func consentRejected(afterConsent: Bool) {
        awaitingPermission = true
        // 首次进入就要单独同意（BR-ID-14）；刚同意过仍被拒时不连着再弹。
        guard !afterConsent, !settlingConsent else {
            problem = "agent.action_failed"
            consentDeclined = true
            return
        }
        requestPermission()
    }
}

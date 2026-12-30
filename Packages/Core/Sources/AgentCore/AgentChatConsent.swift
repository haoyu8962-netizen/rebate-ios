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
        guard let body = Self.consentBody(accepted, version: version) else { return }
        guard accepted else {
            pending = nil
            consentDeclined = true
            recordDecline(body)
            return
        }
        // 进页就弹出的同意没有待发内容，登记后只恢复对话，不替用户发送。
        let outgoing = pending
        let epoch = generation
        busy = true
        // 服务端以最新一条为准：先前的【暂不使用】没送完就先等它，不能让它排到这次同意后面。
        await declining?.value
        guard generation == epoch else { return }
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

    /// 没有点【暂不使用】就离开弹窗（下滑、旁白返回、同意正文没配好时的【关闭】）：同样停在说明页，但用户没有表态，不登记。
    func dismissConsent() {
        guard needsConsent, !busy, !invalid else { return }
        needsConsent = false
        pending = nil
        consentDeclined = true
    }

    /// 【暂不使用】记一条 accepted=false（BR-AI-13）。没记上也不打扰用户：服务端没有同意记录时同样不放行。
    private func recordDecline(_ body: String) {
        declining = Task { [remote, declining] in
            await declining?.value
            _ = await remote.request(ApiCall(operationId: "recordConsent", body: body))
        }
    }

    private static func consentBody(_ accepted: Bool, version: Int) -> String? {
        encode([
            "type": "ai_third_party", "version": version, "accepted": accepted,
            "channel": "agent_sheet", "client_at": ISO8601DateFormatter().string(from: Date()),
        ])
    }

    /// 用户在隐私中心撤回了同意（BR-AI-13）：立刻停止生成、清空页面上的对话，只留说明与【重新同意】。
    /// 重新同意后按服务端历史恢复未过期的对话。
    func consentWithdrawn() {
        // 历史接口先返回 30501 时仍要清除旧对话。reset 保留不可用状态，不会打开权限弹窗。
        guard !invalid else { return }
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

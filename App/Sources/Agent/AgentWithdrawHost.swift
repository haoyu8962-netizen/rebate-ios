import AgentCore
import CouliNetwork
import DesignSystem
import Me
import Privacy
import SwiftUI

/// 把【撤回 AI 服务同意】接到隐私中心：入口由隐私中心画，确认框与结果提示盖在整个导航栈上（与撤回隐私同意同一层）。
struct AgentWithdrawHost: ViewModifier {
    @ObservedObject var withdraw: AgentConsentWithdrawal
    @ObservedObject var gate: RetryAfterGate
    @EnvironmentObject private var config: AppConfig
    @EnvironmentObject private var privacy: PrivacyController
    @EnvironmentObject private var environment: EnvironmentStore
    @EnvironmentObject private var login: AppLogin
    @EnvironmentObject private var me: AppMe
    @State private var toast: CouliToastMessage?

    init(_ withdraw: AgentConsentWithdrawal) {
        self.withdraw = withdraw
        gate = withdraw.gate
    }

    func body(content: Content) -> some View {
        content
            .environment(\.privacyAiConsent, PrivacyAiConsent(
                title: AgentDraftTexts.page["agent.draft.withdraw.row"] ?? "", visible: withdraw.visible,
                enabled: !withdraw.busy && !gate.blocked, source: source, refresh: refresh, ask: withdraw.ask
            ))
            .onChange(of: login.sessionVersion) { _ in check() }
            .onChange(of: environment.switchAttempts) { _ in check() }
            .onChange(of: privacy.state.decision) { _ in check() }
            .onChange(of: config.agentAccess) { _ in check() }
            .couliDialog(isPresented: withdraw.confirming) { dialog }
            .couliToast($toast)
            .onChange(of: withdraw.outcome) { outcome in
                guard let outcome else { return }
                toast = message(outcome)
                withdraw.consumeOutcome()
            }
    }

    /// 已同意隐私政策且读得到登录凭据时才有归属；否则不查、不显示。
    private var owner: RequestOwnership? {
        guard privacy.state.decision == .consented, PrivacyWithdrawalCleanup.runner.credentialsReadable else {
            return nil
        }
        return login.client.currentOwnership(credentialsReadable: true)
    }

    /// 登录状态和 AI 助手配置的标记：冷启动、刚登录时配置晚到，变了就让隐私中心重新查一次。
    private var source: String {
        let access = config.agentAccess
        return "\(login.sessionVersion)-\(access.available ? access.consentVersion ?? 0 : 0)"
    }

    private func refresh() {
        guard let owner else { return }
        Task { await withdraw.refresh(client: login.client, owner: owner, availability: config.agentAccess) }
    }

    /// 身份、环境、同意版本变了：关掉确认框，作废旧身份的入口。
    private func check() {
        if let owner {
            withdraw.discardIfChanged(owner, availability: config.agentAccess)
        } else {
            withdraw.reset()
        }
    }

    /// 与【撤回同意】一致：【取消】是主按钮，点遮罩不关闭。
    private var dialog: CouliDialog {
        let page = AgentDraftTexts.page
        return CouliDialog(
            title: page["agent.draft.withdraw.confirm_title"] ?? "",
            message: page["agent.draft.withdraw.confirm_body"] ?? "", centeredTitle: true,
            probeID: "privacy.dialog.aiWithdraw",
            primary: CouliDialogAction(page["agent.draft.withdraw.cancel"] ?? "") { withdraw.cancel() },
            secondary: CouliDialogAction(page["agent.draft.withdraw.confirm"] ?? "") {
                Task { await withdraw.confirm() }
            }
        )
    }

    private func message(_ outcome: AgentConsentWithdrawal.Outcome) -> CouliToastMessage {
        switch outcome {
        case .done: CouliToastMessage(AgentDraftTexts.page["agent.draft.withdraw.done"] ?? "", icon: .success)
        case .limited: CouliToastMessage(me.deps.texts.text("error.42901"), icon: .info)
        case .failed: CouliToastMessage(me.deps.texts.text("privacy_center.withdraw_failed"), icon: .info)
        }
    }
}

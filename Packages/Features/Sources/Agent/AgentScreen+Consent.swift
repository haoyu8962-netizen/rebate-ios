import AgentCore
import DesignSystem
import SwiftUI

extension AgentScreen {
    /// 没有同意 AI 单独同意：只显示说明与【重新同意】，App 其他功能照常（BR-ID-14）。
    var declined: some View {
        ScrollView {
            VStack(spacing: CouliSpacing.s3) {
                if let problem = chat.problem {
                    Text(verbatim: text(problem)).couliFont(.footnote).foregroundColor(CouliColor.statusWarningText)
                }
                EmptyState(icon: .chat, title: text("agent.draft.consent_needed"),
                           message: text("agent.draft.consent_needed_hint"),
                           actionTitle: text("agent.draft.consent_again"),
                           actionKind: .primary) { chat.askConsentAgain() }
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("agent.consent.declined")
    }
}

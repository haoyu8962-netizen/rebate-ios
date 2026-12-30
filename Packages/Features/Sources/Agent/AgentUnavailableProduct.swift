import AgentCore
import DesignSystem
import SwiftUI

/// 购买中收到停购提示时单独追加到对话末尾，避免历史卡更改位置和编号。
struct AgentUnavailableProduct: View {
    @ObservedObject var chat: AgentChatController
    let actions: AgentActions
    let notice: AgentProductNotice

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            Text(verbatim: actions.text(notice.messageKey))
                .couliFont(.body)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("agent.unavailable.reason")
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s2) {
                if notice.showsRefresh {
                    let label = actions.text("agent.refresh_batch")
                    CouliButton(label, kind: .secondary, size: .compact) {
                        Task { await chat.refreshBatch(notice, message: label) }
                    }
                    .disabled(!chat.canRefresh(notice))
                    .accessibilityIdentifier("agent.unavailable.more")
                    .couliProbe("agent.unavailable.more", role: "hit")
                }
                CouliButton(actions.text(notice.searchKey), kind: .secondary, size: .compact) {
                    guard chat.noticeActive(notice) else { return }
                    actions.similar(notice)
                }
                .accessibilityIdentifier("agent.unavailable.similar")
                .couliProbe("agent.unavailable.similar", role: "hit")
            }
        }
        .couliCard(padding: CouliSpacing.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.unavailable")
    }
}

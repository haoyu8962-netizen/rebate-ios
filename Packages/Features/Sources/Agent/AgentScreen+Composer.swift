import AgentCore
import DesignSystem
import SwiftUI

extension AgentScreen {
    func chipLabel(_ title: String, icon: CouliIcon?, wraps: Bool = false) -> some View {
        HStack(spacing: CouliSpacing.s1) {
            if let icon {
                CouliIconView(icon, size: CouliComponentMetric.iconSmall)
            }
            Text(verbatim: title).couliFont(.footnote)
                .lineLimit(wraps ? nil : 1)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: wraps)
        }
    }

    // 用户主动粘贴走商品解析，额度用完仍可使用。查订单是一次手动发送，受 AI 配额限制。
    private var shortcuts: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: CouliSpacing.s2) {
                actions.paste
                Button { send(text("agent.chip.orders")) } label: {
                    chipLabel(text("agent.chip.orders"), icon: .orders)
                }
                .buttonStyle(AgentChipStyle())
                .disabled(chat.quotaReset != nil || chat.waitingForReply)
                .accessibilityIdentifier("agent.chip.orders")
                ForEach(actions.shortcuts, id: \.id) { item in
                    Button(action: item.action) { chipLabel(item.title, icon: item.icon) }
                        .buttonStyle(AgentChipStyle())
                        .accessibilityIdentifier(item.id)
                }
            }
            .padding(.horizontal, CouliSpacing.s4)
        }
        .disabled(chat.busy || chat.needsConsent)
    }

    @ViewBuilder var composer: some View {
        if chat.quotaReset != nil {
            VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                shortcuts
                footnote(text("agent.quota.input_disabled")).padding(.horizontal, CouliSpacing.s4)
            }
            .padding(.vertical, CouliSpacing.s3)
        } else if chat.expired || chat.requireNewConversation {
            CouliButton(text("agent.new_chat"), fillsWidth: true, action: chat.newConversation)
                .padding(CouliSpacing.s4)
        } else {
            VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                if let context = chat.context {
                    Button { chat.clearContext() } label: {
                        HStack(spacing: CouliSpacing.s1) {
                            Text(verbatim: contextName(context)).couliFont(.footnote)
                            CouliIconView(.close, size: CouliComponentMetric.iconSmall)
                        }
                        .foregroundColor(CouliColor.brandEmphasis)
                        .padding(.horizontal, CouliSpacing.s3)
                        .frame(minHeight: CouliHitTarget.minimum)
                        .background(CouliColor.brandSubtle, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(chat.busy || chat.needsConsent)
                    .padding(.horizontal, CouliSpacing.s4)
                } else {
                    shortcuts
                }
                HStack(alignment: .bottom, spacing: CouliSpacing.s2) {
                    TextField(text("agent.input_placeholder"), text: $chat.draft, axis: .vertical)
                        .lineLimit(1...5).focused($editing)
                        .couliFont(.body)
                        .autocorrectionDisabled().disabled(chat.busy)
                        .padding(.horizontal, CouliSpacing.s3)
                        .padding(.vertical, CouliSpacing.s2)
                        .frame(minHeight: CouliHitTarget.minimum)
                        .background(CouliColor.backgroundSurface,
                                    in: RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                                .strokeBorder(editing ? CouliColor.borderActive : CouliColor.borderControl,
                                              lineWidth: CouliComponentMetric.controlBorderWidth)
                        )
                        .accessibilityIdentifier("agent.input")
                    if chat.sending {
                        squareButton("stop.fill", label: text("agent.stop"), enabled: chat.canStop) {
                            Task { await chat.stop() }
                        }
                        .accessibilityIdentifier("agent.stop")
                    } else {
                        squareButton("arrow.up", label: text("agent.send"), enabled: !chat.busy &&
                            !chat.waitingForReply &&
                            !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                                send(chat.draft)
                            }
                            .accessibilityIdentifier("agent.send")
                    }
                }
                .padding(.horizontal, CouliSpacing.s4)
            }
            .frame(maxWidth: 680)
            .padding(.vertical, CouliSpacing.s3)
            .frame(maxWidth: .infinity)
        }
    }

    private func squareButton(
        _ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .couliFont(.body, weight: .couliSemibold)
                .foregroundColor(enabled ? CouliColor.textInverse : CouliColor.textSecondary)
                .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                .background(enabled ? CouliColor.brandPrimary : CouliColor.backgroundMuted,
                            in: RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(Text(verbatim: label))
    }

    private func contextName(_ context: AgentContext) -> String {
        switch context {
        case .order: text("agent.context.order")
        case .product: text("agent.context.product")
        }
    }
}

/// 白底描边胶囊（快捷入口、追问建议）。
struct AgentChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chip(configuration: configuration)
    }

    private struct Chip: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .foregroundColor(enabled ? CouliColor.textPrimary : CouliColor.textSecondary)
                .padding(.horizontal, CouliSpacing.s3)
                .padding(.vertical, CouliSpacing.s1)
                .frame(minHeight: CouliHitTarget.minimum)
                .background(configuration.isPressed ? CouliColor.backgroundMuted : CouliColor.backgroundSurface,
                            in: Capsule())
                .overlay(Capsule().strokeBorder(CouliColor.borderSubtle,
                                                lineWidth: CouliComponentMetric.controlBorderWidth))
                .contentShape(Capsule())
        }
    }
}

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
        // 横向空间足够时保留图标。窄屏先完整显示所有文字与触控区，动态字号再大时保留横向滚动。
        ViewThatFits(in: .horizontal) {
            shortcutRow()
            if !typeSize.isAccessibilitySize {
                shortcutRow(labelOnly: true, spacing: CouliSpacing.s2)
                shortcutRow(labelOnly: true, spacing: CouliSpacing.s1)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                shortcutRow()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(chat.busy || chat.needsConsent)
    }

    private func shortcutRow(labelOnly: Bool = false, spacing: CGFloat = CouliSpacing.s2) -> some View {
        let style = AgentChipStyle(inset: labelOnly ? spacing : CouliSpacing.s3)
        return HStack(spacing: spacing) {
            actions.paste
            Button { send(text("agent.chip.orders")) } label: {
                chipLabel(text("agent.chip.orders"), icon: labelOnly ? nil : .orders)
            }
            .buttonStyle(style)
            .disabled(chat.quotaReset != nil || chat.waitingForReply)
            .accessibilityIdentifier("agent.chip.orders")
            ForEach(actions.shortcuts, id: \.id) { item in
                Button(action: item.action) { chipLabel(item.title, icon: labelOnly ? nil : item.icon) }
                    .buttonStyle(style)
                    .accessibilityIdentifier(item.id)
            }
        }
        .padding(.horizontal, labelOnly ? CouliSpacing.s3 : CouliSpacing.s4)
        .fixedSize(horizontal: true, vertical: false)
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
                    }
                    .buttonStyle(AgentChipStyle(tinted: true))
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
        }
        .buttonStyle(AgentSquareButtonStyle())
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
    /// 品牌浅底、强调色字（输入框上方的「正在问：订单 / 商品 ×」）；缺省 = 白底描边的快捷入口。
    var tinted = false
    var inset = CouliSpacing.s3

    func makeBody(configuration: Configuration) -> some View {
        Chip(configuration: configuration, tinted: tinted, inset: inset)
    }

    private struct Chip: View {
        let configuration: ButtonStyleConfiguration
        let tinted: Bool
        let inset: CGFloat
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .foregroundColor(foreground)
                .padding(.horizontal, inset)
                .padding(.vertical, CouliSpacing.s1)
                .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                .background(background, in: Capsule())
                .overlay(Capsule().strokeBorder(tinted ? .clear : CouliColor.borderSubtle,
                                                lineWidth: CouliComponentMetric.controlBorderWidth))
                .contentShape(Capsule())
        }

        private var foreground: Color {
            guard tinted else { return enabled ? CouliColor.textPrimary : CouliColor.textSecondary }
            return enabled ? CouliColor.brandEmphasis : CouliColor.token("button.primary.disabled.text")
        }

        // 禁用用实色令牌（不降透明度）；按下换底色。
        private var background: Color {
            guard tinted else {
                return configuration.isPressed ? CouliColor.backgroundMuted : CouliColor.backgroundSurface
            }
            if !enabled {
                return CouliColor.token("button.primary.disabled.background")
            }
            return configuration.isPressed ? CouliColor.backgroundMuted : CouliColor.brandSubtle
        }
    }
}

/// 发送 / 停止方块按钮：取主按钮令牌的默认 / 按下 / 禁用三态（button.primary.*），点按区 44×44。
struct AgentSquareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Square(configuration: configuration)
    }

    private struct Square: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let state = !enabled ? "disabled" : (configuration.isPressed ? "pressed" : "default")
            let shape = RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
            configuration.label
                .foregroundColor(CouliColor.token("button.primary.\(state).text"))
                .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                .background(CouliColor.token("button.primary.\(state).background"), in: shape)
                .contentShape(shape)
        }
    }
}

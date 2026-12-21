import AgentCore
import DesignSystem
import SwiftUI

extension AgentScreen {
    var welcome: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            hero
            if !chat.availability.examples.isEmpty {
                examples
            }
        }
        .accessibilityIdentifier("agent.welcome")
    }

    private var hero: some View {
        HStack(spacing: CouliSpacing.s2) {
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                HStack(spacing: CouliSpacing.s1) {
                    CouliIconView(.chat, size: CouliComponentMetric.iconSmall)
                    Text(verbatim: text("agent.name")).couliFont(.footnote, weight: .couliSemibold)
                }
                Text(verbatim: text("agent.draft.hero_title"))
                    .couliFont(.title, weight: .couliBold)
                    .padding(.top, CouliSpacing.s2)
                Text(verbatim: text("agent.draft.hero_hint")).couliFont(.footnote)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let art = actions.heroArt, !typeSize.isAccessibilitySize {
                art.frame(width: CouliPendingTokenMetric.emptyIllustration,
                          height: CouliPendingTokenMetric.emptyIllustration)
                    .accessibilityHidden(true)
            }
        }
        .padding(CouliSpacing.s4)
        .foregroundColor(CouliColor.statusSuccessText)
        .background(CouliColor.statusSuccessBackground,
                    in: RoundedRectangle(cornerRadius: CouliRadius.panel, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // 示例来自服务端配置，条数不定；图标按位置循环，只作装饰。
    private static let exampleIcons: [CouliIcon] = [.chat, .search, .clock, .trend]

    private var examples: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: text("agent.examples_title"))
                .couliFont(.body, weight: .couliSemibold)
                .foregroundColor(CouliColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, CouliSpacing.s1)
            ForEach(Array(chat.availability.examples.enumerated()), id: \.offset) { index, example in
                if index > 0 {
                    Rectangle().fill(CouliColor.borderSubtle)
                        .frame(height: CouliComponentMetric.controlBorderWidth)
                }
                Button {
                    chat.draft = example
                    editing = true
                } label: {
                    HStack(spacing: CouliSpacing.s3) {
                        CouliIconView(Self.exampleIcons[index % Self.exampleIcons.count])
                            .foregroundColor(CouliColor.brandPrimary)
                        Text(verbatim: example)
                            .couliFont(.body)
                            .foregroundColor(CouliColor.textPrimary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        CouliIconView(.chevron, size: CouliComponentMetric.iconSmall)
                            .foregroundColor(CouliColor.textSecondary)
                    }
                    .padding(.vertical, CouliSpacing.s2)
                    .frame(minHeight: CouliHitTarget.minimum)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
            }
        }
        .couliCard()
    }
}

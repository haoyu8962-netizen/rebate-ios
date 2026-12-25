import DesignSystem
import SwiftUI

/// 说明类卡片的显示内容：文字、金额和按钮都由 App 按现有字典与规则备好，这里只排版。
public enum AgentCardContent {
    public struct CardButton {
        public let title: String
        public let action: () -> Void

        public init(_ title: String, action: @escaping () -> Void) {
            self.title = title
            self.action = action
        }
    }

    public struct Order {
        public let platform: String
        public let platformCode: String
        public let title: String?
        public let status: String
        public let reason: String?
        public let rebate: AmountNote?
        public let period: String?

        public init(platform: String, platformCode: String, title: String?, status: String, reason: String?,
                    rebate: AmountNote?, period: String?) {
            self.platform = platform
            self.platformCode = platformCode
            self.title = title
            self.status = status
            self.reason = reason
            self.rebate = rebate
            self.period = period
        }
    }

    public struct Earnings {
        public let amounts: [AmountGridItem]
        public let withdrawalLabel: String
        /// 最近一笔提现的状态标题；没有提现记录为 nil，整行不显示。
        public let withdrawalStatus: String?
        public let withdrawal: AmountNote?
        public let updated: String

        public init(amounts: [AmountGridItem], withdrawalLabel: String, withdrawalStatus: String?,
                    withdrawal: AmountNote?, updated: String) {
            self.amounts = amounts
            self.withdrawalLabel = withdrawalLabel
            self.withdrawalStatus = withdrawalStatus
            self.withdrawal = withdrawal
            self.updated = updated
        }
    }

    /// 图标 + 说明 + 一个按钮：登录、绑手机、客服、页面引导。
    case prompt(icon: CouliIcon, title: String, detail: String?, button: CardButton)
    case order(Order, hidden: Bool, button: CardButton)
    case earnings(Earnings, hidden: Bool, buttons: [CardButton])
    /// 历史对话里的收益卡：只有说明与按钮，不显示任何金额。
    case earningsHistory(String, buttons: [CardButton])
}

struct AgentInfoCardView: View {
    let content: AgentCardContent

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            switch content {
            case let .prompt(icon, title, detail, button):
                prompt(icon, title, detail)
                CouliButton(button.title, kind: .secondary, fillsWidth: true, action: button.action)
                    .accessibilityIdentifier("agent.card.action")
            case let .order(order, hidden, button):
                details(order, hidden: hidden)
                CouliButton(button.title, kind: .secondary, fillsWidth: true, action: button.action)
                    .accessibilityIdentifier("agent.card.action")
            case let .earnings(earnings, hidden, buttons):
                summary(earnings, hidden: hidden)
                row(buttons)
            case let .earningsHistory(text, buttons):
                line(text, .body, CouliColor.textPrimary)
                row(buttons)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .couliCard(padding: CouliSpacing.s3)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.card")
    }

    private func line(_ text: String, _ style: CouliTextStyle, _ color: Color) -> some View {
        Text(verbatim: text).couliFont(style).foregroundColor(color).fixedSize(horizontal: false, vertical: true)
    }

    private func prompt(_ icon: CouliIcon, _ title: String, _ detail: String?) -> some View {
        HStack(spacing: CouliSpacing.s3) {
            CouliIconView(icon)
                .foregroundColor(CouliColor.brandPrimary)
                .padding(CouliSpacing.s2)
                .background(CouliColor.brandSubtle,
                            in: RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                line(title, .body, CouliColor.textPrimary)
                if let detail {
                    line(detail, .footnote, CouliColor.textSecondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func details(_ order: AgentCardContent.Order, hidden: Bool) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            if let title = order.title, !order.platform.isEmpty {
                BadgedTitle(platform: order.platform, platformCode: order.platformCode, title: title, style: .body,
                            weight: .couliSemibold, lineLimit: 2, solidBadge: true)
            } else if let title = order.title {
                line(title, .body, CouliColor.textPrimary)
            } else if !order.platform.isEmpty {
                PlatformBadge(order.platform, platformCode: order.platformCode)
            }
            line(order.status, .body, CouliColor.textPrimary)
            if let reason = order.reason {
                line(reason, .footnote, CouliColor.textSecondary)
            }
            if let rebate = order.rebate {
                AmountNoteText(rebate, hidden: hidden, weight: .couliSemibold).foregroundColor(CouliColor.rebateText)
            }
            if let period = order.period {
                line(period, .footnote, CouliColor.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func summary(_ earnings: AgentCardContent.Earnings, hidden: Bool) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            AmountGrid(items: earnings.amounts, amountHidden: hidden)
            if let status = earnings.withdrawalStatus {
                VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                    line(earnings.withdrawalLabel, .footnote, CouliColor.textSecondary)
                    line(status, .body, CouliColor.textPrimary)
                    if let amount = earnings.withdrawal {
                        AmountNoteText(amount, hidden: hidden).foregroundColor(CouliColor.textSecondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            line(earnings.updated, .caption, CouliColor.textSecondary)
        }
    }

    private func row(_ buttons: [AgentCardContent.CardButton]) -> some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s2) {
            ForEach(Array(buttons.enumerated()), id: \.offset) { index, button in
                CouliButton(button.title, kind: .secondary, size: .compact, action: button.action)
                    .accessibilityIdentifier("agent.card.action.\(index)")
            }
        }
    }
}

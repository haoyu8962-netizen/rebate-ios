import DesignSystem
import SwiftUI
import WalletCore

extension WithdrawScreen {
    /// 原生须知只读本页有效的规则和引导；外部说明仍受 helpTarget 校验。
    func rulesSheet(_ snapshot: WithdrawSnapshot, display: WithdrawRulesDisplay,
                    actions: WithdrawActions) -> some View {
        CouliFormSheet(title: texts.text("withdraw.notice.title"), closeLabel: texts.text("wallet.help.close"),
                       closeID: "withdraw.notice.close", onClose: { rulesHelp = false }, content: {
                           ruleSection("withdraw.notice.limits") {
                               RecordText(texts.format("withdraw.remaining_counts", [
                                   "daily": String(display.dailyRemaining), "monthly": String(display.monthlyRemaining),
                               ]), style: .footnote, color: CouliColor.textPrimary)
                               if let maximum = display.allFen {
                                   RecordText(texts.format("withdraw.max_line", ["amount": WalletMoney.text(maximum)]),
                                              style: .footnote, color: CouliColor.textPrimary)
                                       .accessibilityLabel(Text(verbatim: texts.format(
                                           "withdraw.max_line", ["amount": WalletMoney.spoken(maximum)]
                                       )))
                               }
                           }
                           rulesGuide(snapshot, actions: actions)
                           ruleSection("withdraw.notice.time") {
                               RecordText(display.slaText, style: .footnote, color: CouliColor.textPrimary)
                               RecordText(
                                   texts.text("wallet.help.fee_tax"),
                                   style: .footnote,
                                   color: CouliColor.textSecondary
                               )
                               RecordText(
                                   texts.text("withdraw.irrevocable"),
                                   style: .footnote,
                                   color: CouliColor.textSecondary
                               )
                           }
                           if snapshot.helpTarget != nil {
                               CouliButton(texts.text("withdraw.guide.rules"), kind: .text, size: .compact) {
                                   rulesHelp = false
                                   actions.rules()
                               }
                               .accessibilityIdentifier("withdraw.notice.article")
                           }
                       }, actions: {
                           CouliButton(texts.text("wallet.help.ok"), kind: .secondary, fillsWidth: true) {
                               rulesHelp = false
                           }
                           .accessibilityIdentifier("withdraw.notice.ok")
                           .padding(CouliSpacing.s4)
                       })
    }

    @ViewBuilder private func rulesGuide(_ snapshot: WithdrawSnapshot, actions: WithdrawActions) -> some View {
        if snapshot.guide.actionRaw != WithdrawBlockGuide.none {
            WalletWarningBlock(iconProbe: "withdraw.notice.guide.icon") {
                VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                    RecordText(texts.text(snapshot.guide.textKey), style: .footnote,
                               color: CouliColor.statusWarningText)
                    if let key = snapshot.guide.buttonKey {
                        CouliButton(texts.text(key), kind: .secondary, size: .compact) {
                            rulesHelp = false
                            actions.guide()
                        }
                        .accessibilityIdentifier("withdraw.notice.guide")
                    }
                }
            }
        }
    }

    private func ruleSection(_ key: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            RecordText(texts.text(key), style: .body, weight: .couliSemibold, color: CouliColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
            rows()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

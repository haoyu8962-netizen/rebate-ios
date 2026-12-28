import DesignSystem
import Generated
import OrderCore
import SwiftUI

// APP-08v-b 订单详情的小部件（brief §2.4；金额按第 4 批新稿改为一个大金额 + 实付小字）：卡内按钮（视觉 40 + 透明命中扩展，G-O06）、
// 强调色文字入口（命中 44）、骨架。测量只在有接收方（Debug 测试宿主）时上报，Release 没有接收方、不多画任何视图。

/// 详情状态卡的金额（第 4 批新稿）：一个大金额（标题级 700，状态色调；返利类格优先，没有时为实付 / 已付定金，`OrderPrimaryAmount`），
/// 大金额是返利类格时下面另起一行小字「实付金额 ¥x」（次文字色，列表卡上拿掉的实付在这里看）。取值、标签、隐藏规则同原两列金额格：
/// 只用服务端字段、null 不补 0；隐藏开关只管返利类格（「****」，读「金额已隐藏」），实付 / 定金不隐藏。读屏每格一项「标签，金额」。
struct OrderDetailAmounts: View {
    let summary: OrderSummary
    let texts: OrderTexts
    let hidden: Bool

    var body: some View {
        let primary = OrderPrimaryAmount.cell(summary)
        let slots = OrderAmountProjection(summary, surface: .detail)
        let left = OrderAmountCells.view(summary).left
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            if let primary {
                cell(primary.cell, rebate: primary.rebate, style: .heading, weight: .couliBold,
                     probe: primary.rebate ? "orderDetail.amount.rebate" : "orderDetail.amount.paid")
                    .foregroundColor(OrderPrimaryAmount.color(primary.cell, rebate: primary.rebate, hidden: hidden,
                                                              status: summary.displayStatus,
                                                              expected: primary.rebate ? slots.rebate : slots.paid))
            }
            if primary?.rebate != false {
                cell(left, rebate: false, style: .footnote, weight: .regular, probe: "orderDetail.amount.paid")
                    .foregroundColor(CouliColor.textSecondary)
            }
        }
    }

    private func cell(_ cell: AmountCellView, rebate: Bool, style: CouliTextStyle, weight: Font.Weight,
                      probe: String) -> some View {
        let fields = OrderAmountProjection(summary, surface: .detail)
        let expected = rebate ? fields.rebate : fields.paid
        let text = OrderListAmountText.display(cell, hidden: hidden, expected: expected)
        let label = texts.text(cell.labelKey)
        let spoken = OrderListAmountText.spoken(cell, hidden: hidden, expected: expected, texts: texts) ?? ""
        return OrderAmountLine(label: label, amount: text, style: style, weight: weight, probe: probe)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: spoken.isEmpty ? label : label + PriceTerms.spokenPause + spoken))
    }
}

/// 卡内按钮（G-O06：reason.action 按钮、扣回【查看流水】、未知状态【刷新】）：视觉高 40、圆角 12、14/600；一个时描边次按钮，
/// 两个时首个实心主按钮。命中区 = 视觉框上下各扩 2（≥ 44）、最小宽 44，只扩透明区、不撑高视觉（brief §9 风险 1）。
/// 不用共用 `CouliButton`（它的最小高 48 会撑高视觉 40；Android 决策 3 同做法），颜色取同一组按钮令牌。
struct OrderDetailCardButton: View {
    let title: String
    let filled: Bool
    let probe: String
    var enabled = true
    let action: () -> Void

    static let visualHeight = CouliSpacing.s10

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .couliFont(.footnote, weight: .couliSemibold)
                .foregroundColor(foreground)
                .fixedSize()
                .couliTextNaturalProbe(probe + ".label", role: "text", text: title, style: .footnote,
                                       weight: .couliSemibold)
                .padding(.horizontal, CouliSpacing.s4)
                // 大字号下按钮随文字增高、字与边框留出上下各 8（默认字号仍是视觉 40）
                .padding(.vertical, CouliSpacing.s2)
                .frame(minHeight: Self.visualHeight)
                .background(RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous).fill(background))
                .overlay(
                    RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                        .strokeBorder(filled ? .clear : CouliColor.borderControl,
                                      lineWidth: CouliComponentMetric.controlBorderWidth)
                )
                .couliProbe(probe, role: "button")
                .padding(.vertical, (CouliHitTarget.minimum - Self.visualHeight) / 2)
                .frame(minWidth: CouliHitTarget.minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(OrderChipButtonStyle())
        .disabled(!enabled)
        .couliProbe(probe + ".hit", role: "hit")
    }

    private var foreground: Color {
        guard enabled else { return CouliColor.token("button.primary.disabled.text") }
        return filled ? CouliColor.token("button.primary.default.text") : CouliColor.textPrimary
    }

    private var background: Color {
        guard enabled else { return CouliColor.token("button.primary.disabled.background") }
        return filled ? CouliColor.token("button.primary.default.background") : CouliColor.backgroundSurface
    }
}

/// 强调色文字入口（「查看说明 ›」「查看申诉进度 ›」「查看商品 ›」「查看流水」）：14/600 `brand.emphasis`（可带 16 ›）；
/// 命中区 ≥ 44 × 44（视觉文字在命中区内，不加底色）。
struct OrderDetailLink: View {
    let title: String
    let probe: String
    var chevron = true
    var alignment: Alignment = .leading
    /// true：布局按命中区 44 占位（下方紧接另一个可点目标时，两个命中区由容器留出空间、互不重叠——Android b 评审 r1 S2-2）；
    /// false：布局只占文字行高，命中区上下透明外扩（附近没有别的可点目标时用，视觉间距与画板一致）。
    var reservesHitSpace = true
    let action: () -> Void
    @ScaledMetric(relativeTo: CouliTextStyle.footnote.relativeTo)
    private var lineHeight = CouliTextStyle.footnote.baseSize * CouliTextStyle.footnote.lineHeightMultiple

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: CouliSpacing.s0) {
                Text(verbatim: title)
                    .couliFont(.footnote, weight: .couliSemibold)
                    .fixedSize(horizontal: false, vertical: true)
                    .couliLineBox(.footnote)
                if chevron {
                    CouliIconView(.chevron, size: CouliComponentMetric.iconInline, relativeTo: .footnote)
                }
            }
            .foregroundColor(CouliColor.brandEmphasis)
            .couliProbe(probe + ".label", role: "label")
            .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum, alignment: alignment)
            .contentShape(Rectangle())
        }
        .buttonStyle(OrderChipButtonStyle())
        .couliProbe(probe, role: "hit")
        .padding(.vertical, reservesHitSpace ? 0 : -max((CouliHitTarget.minimum - lineHeight) / 2, 0))
        .accessibilityLabel(Text(verbatim: title))
    }
}

/// 灰胶囊（WAITING「预计 {M} 月结算」、「申诉中」）：高 22（最小高，随字号增高）、左右 8、`background.muted`、12 次文字，可带 14 图标。
struct OrderDetailMutedPill: View {
    let text: String
    let probe: String
    var icon: CouliIcon?

    var body: some View {
        HStack(alignment: .center, spacing: CouliSpacing.s1) {
            if let icon {
                CouliIconView(icon, size: CouliComponentMetric.iconSmall, relativeTo: .caption)
            }
            OrderProbedText(text, style: .caption, probeID: probe + ".label")
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundColor(CouliColor.textSecondary)
        .padding(.horizontal, CouliSpacing.s2)
        .frame(minHeight: CouliComponentMetric.tagMinHeight)
        .background(Capsule().fill(CouliColor.backgroundMuted))
        .couliProbe(probe, role: "pill", text: text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
    }
}

/// 详情加载骨架（brief §2.5）：按真实结构摆三块——状态卡（标题行 + 两列数字块）、商品卡（徽标 + 64 图 + 三行）、时间线 4 行。
struct OrderDetailSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                HStack(spacing: CouliSpacing.s2) {
                    SkeletonBlock(width: 20, height: 20)
                    SkeletonBlock(width: 160, height: 20)
                }
                HStack(alignment: .bottom, spacing: CouliSpacing.s4) {
                    SkeletonBlock(width: 96, height: 36)
                    SkeletonBlock(width: 80, height: 28)
                }
            }
            .couliCard()
            .couliProbe("orderDetail.skeleton.status", role: "skeleton")
            VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                SkeletonBlock(width: 60, height: 22)
                HStack(alignment: .top, spacing: CouliSpacing.s3) {
                    SkeletonBlock(width: OrderLayout.imageSize, height: OrderLayout.imageSize)
                    VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                        SkeletonBlock(height: 16)
                        SkeletonBlock(width: 60, height: 12)
                        SkeletonBlock(width: 180, height: 12)
                    }
                }
            }
            .couliCard()
            VStack(alignment: .leading, spacing: CouliSpacing.s4) {
                ForEach(0..<4, id: \.self) { _ in
                    HStack(alignment: .top, spacing: CouliSpacing.s3) {
                        SkeletonBlock(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                            SkeletonBlock(width: 72, height: 14)
                            SkeletonBlock(width: 120, height: 12)
                        }
                    }
                }
            }
            .couliCard()
        }
    }
}

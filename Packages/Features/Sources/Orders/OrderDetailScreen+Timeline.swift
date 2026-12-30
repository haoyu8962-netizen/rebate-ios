import DesignSystem
import Generated
import OrderCore
import SwiftUI

/// 时间线节点的画法（纯视图，按画板）：已发生 / 当前 / 未发生。
enum OrderTimelineNodeKind {
    case done
    case current
    case future

    /// 当前节点只在状态本身落在时间线某节点上时标（Android b 决策 2 同口径）：WAITING 为「预计 {M} 月结算」行，PAID / DEPOSIT_PAID /
    /// 已结算 / 部分扣回 / 已扣回 / 已失效为最后一个已发生节点；售后处理中、入账核对中、本单无返利、未知状态不标。
    static func current(_ status: DisplayStatus, _ rows: [TimelineRow]) -> Int? {
        let marked: Set<DisplayStatus> = [
            .paid, .depositPaid, .waiting, .credited, .creditedPartClawed, .clawedBack, .invalid,
        ]
        guard marked.contains(status) else { return nil }
        if let month = rows.firstIndex(where: { $0.monthText != nil }) {
            return month
        }
        return rows.lastIndex { !$0.grey }
    }
}

extension OrderDetailScreen {
    // MARK: - 订单进度

    /// 订单进度卡（第 4 批新稿）：标题「订单进度」17/600 → 节点行：左侧 16 宽轨道（已发生 8 实心状态色调、未发生 8 空心 `border.control`
    /// 描边、当前节点加浅色外环）+ 节点名 14（当前 600 状态色调）+ 行尾时间 12 次文字（放不下时换到名称下一行）；节点间 1 竖线（两端都已发生
    /// 用状态色调，否则 `border.subtle`）。节点、顺序、置灰与 G16 月份规则不变。
    @ViewBuilder func timelineCard(_ detail: OrderDetail) -> some View {
        let status = detail.summary.displayStatus
        let rows = OrderTimelineView.rows(status, detail.timeline, nowMs: config.now())
        if !rows.isEmpty {
            let current = OrderTimelineNodeKind.current(status, rows)
            let tone = OrderTone.color(status)
            VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                OrderProbedText(texts.pick(OrderKeys.progress, or: OrderKeys.timeline), style: .body,
                                weight: .couliSemibold, probeID: "orderDetail.timeline.title")
                    .foregroundColor(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        let kind: OrderTimelineNodeKind = index == current ? .current : (row.grey ? .future : .done)
                        // 到下一节点的竖线色（最后一个节点没有竖线）：两端都已发生用状态色调
                        let line: Color? = index == rows.count - 1 ? nil
                            : (!row.grey && !rows[index + 1].grey ? tone : CouliColor.borderSubtle)
                        timelineRow(row, index: index, kind: kind, tone: tone, line: line)
                    }
                }
            }
            .couliCard()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: texts.pick(OrderKeys.progress, or: OrderKeys.timeline)))
            .accessibilityIdentifier("orderDetail.timeline")
            .couliProbe("orderDetail.timeline", role: "card")
        }
    }

    func timelineLabel(_ row: TimelineRow) -> String {
        switch row.node {
        case .depositPaid, .finalPaid:
            // 「付定金 {time}」「付尾款 {time}」：只取名称（同一个键的 fallback），时间单独放（OrderDetailPresale-v2）
            texts.format(row.labelKey, [:]).trimmingCharacters(in: .whitespaces)
        case .creditExpected:
            row.monthText.map { texts.format(OrderKeys.creditExpectedMonth, ["credit_period": $0]) }
                ?? texts.text(row.labelKey)
        default:
            texts.text(row.labelKey)
        }
    }

    func timelineRow(_ row: TimelineRow, index: Int, kind: OrderTimelineNodeKind, tone: Color,
                     line: Color?) -> some View {
        // 圆点槽高 = 节点名首行行高（随系统字号缩放），圆点居中即对齐首行文字中线
        let dotArea = timelineDotArea.rounded()
        let labelColor: Color = switch kind {
        case .current: tone
        case .future: CouliColor.textSecondary
        case .done: CouliColor.textPrimary
        }
        let label = Text(verbatim: timelineLabel(row))
            .couliFont(.footnote, weight: kind == .current ? .couliSemibold : .regular)
            .foregroundColor(labelColor)
            .fixedSize(horizontal: false, vertical: true)
            .couliLineBox(.footnote)
        return HStack(alignment: .top, spacing: CouliSpacing.s3) {
            timelineDot(kind, tone: tone, probe: "orderDetail.timeline.dot.\(index)")
                .frame(width: CouliSpacing.s4, height: dotArea)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s2) {
                    label.layoutPriority(1)
                    Spacer(minLength: CouliSpacing.s2)
                    timelineTime(row, current: kind == .current)
                        .fixedSize()
                }
                VStack(alignment: .leading, spacing: 0) {
                    label
                    timelineTime(row, current: kind == .current)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, line == nil ? 0 : CouliSpacing.s4)
        }
        .overlay(alignment: .topLeading) {
            if let line {
                // 节点间 1 竖线：从本节点圆点下方到本行底（下一节点之前）
                Rectangle()
                    .fill(line)
                    .frame(width: CouliComponentMetric.controlBorderWidth)
                    .frame(maxHeight: .infinity)
                    .couliProbe("orderDetail.timeline.line.\(index)", role: "line")
                    .padding(.top, dotArea / 2 + CouliSpacing.s2)
                    .padding(.leading, (CouliSpacing.s4 - CouliComponentMetric.controlBorderWidth) / 2)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        // 读屏按节点画法读出「已完成 / 当前进度 / 未发生」（V-3：不只靠颜色与圆点区分；WAITING 的「预计 X 月结算」行
        // 没有时间但是当前节点，按当前读）
        .accessibilityValue(Text(verbatim: timelineStateText(kind)))
        .accessibilityIdentifier("orderDetail.timeline.\(row.node.rawValue)")
    }

    func timelineStateText(_ kind: OrderTimelineNodeKind) -> String {
        switch kind {
        case .done: texts.text(OrderKeys.nodeDone)
        case .current: texts.text(OrderKeys.nodeCurrent)
        case .future: texts.text(OrderKeys.notHappened)
        }
    }

    @ViewBuilder func timelineTime(_ row: TimelineRow, current: Bool) -> some View {
        if let time = row.time {
            Text(verbatim: time)
                .couliFont(.caption, weight: current ? .couliSemibold : .regular, monospacedDigits: true)
                .foregroundColor(current ? CouliColor.textPrimary : CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .couliLineBox(.caption)
        }
    }

    @ViewBuilder func timelineDot(_ kind: OrderTimelineNodeKind, tone: Color, probe: String) -> some View {
        let size = CouliSpacing.s2
        switch kind {
        case .current:
            ZStack {
                Circle().fill(CouliColor.backgroundMuted)
                    .frame(width: CouliSpacing.s4, height: CouliSpacing.s4)
                Circle().fill(tone)
                    .frame(width: size, height: size)
                    .couliProbe(probe, role: "dot")
            }
            .accessibilityHidden(true)
        case .done:
            Circle().fill(tone)
                .frame(width: size, height: size)
                .couliProbe(probe, role: "dot")
                .accessibilityHidden(true)
        case .future:
            Circle().fill(CouliColor.backgroundSurface)
                .overlay(Circle().strokeBorder(
                    CouliColor.borderControl,
                    lineWidth: CouliComponentMetric.controlBorderWidth
                ))
                .frame(width: size, height: size)
                .couliProbe(probe, role: "dot")
                .accessibilityHidden(true)
        }
    }
}

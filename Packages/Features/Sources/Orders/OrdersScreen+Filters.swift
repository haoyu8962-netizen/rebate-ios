import DesignSystem
import Generated
import OrderCore
import SwiftUI

/// 筛选行（第 4 批新稿）：一行三个等宽下拉——状态（系统菜单，取值同原状态分组胶囊 `OrderQuery.groups`）、平台、月份（沿用原半屏单选）。
/// 视觉白底圆角 12、14 字 + 下箭头，已选非默认值时浅强调底 + 强调色 600；最小高 44（命中区即视觉框）；大字号下文字在框内换行、不截断。
extension OrdersScreen {
    var filterRow: some View {
        HStack(alignment: .top, spacing: CouliSpacing.s2) {
            statusMenu
            filterButton(
                label: snapshot.query.platform.map { texts.text("platform." + $0) }
                    ?? texts.text(OrderKeys.allPlatforms),
                chosen: snapshot.query.platform != nil, sheet: .platform, focus: $platformFocused
            )
            filterButton(label: monthLabel, chosen: snapshot.query.month != nil, sheet: .month, focus: $monthFocused)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 状态下拉：选项与原分组胶囊同一组取值、同一标识（orders.group.<group>），选中项带对勾；42901 禁用期整个下拉置灰。
    var statusMenu: some View {
        let current = snapshot.query.group
        let label = current == OrderQuery.all
            ? texts.pick(OrderKeys.allStatus, or: OrderKeys.groupPrefix + OrderQuery.all)
            : texts.text(OrderKeys.groupPrefix + current)
        return Menu {
            ForEach(OrderQuery.groups, id: \.self) { group in
                Button {
                    controller.setGroup(group)
                } label: {
                    if group == current {
                        Label {
                            Text(verbatim: texts.text(OrderKeys.groupPrefix + group))
                        } icon: {
                            Image(systemName: "checkmark")
                        }
                    } else {
                        Text(verbatim: texts.text(OrderKeys.groupPrefix + group))
                    }
                }
                .accessibilityAddTraits(group == current ? [.isSelected] : [])
                .accessibilityIdentifier("orders.group.\(group)")
            }
        } label: {
            OrderFilterLabel(label: label, chosen: current != OrderQuery.all, probe: "orders.filter.status")
        }
        .disabled(snapshot.blocked)
        .couliProbe("orders.filter.status.hit", role: "hit")
        .accessibilityIdentifier("orders.filter.status")
    }

    var monthLabel: String {
        guard let month = snapshot.query.month, let parts = OrderFormat.monthParts(month) else {
            return texts.text(OrderKeys.allMonths)
        }
        return texts.format(OrderKeys.monthItem, ["year": parts.year, "month": parts.month])
    }

    func filterButton(
        label: String, chosen: Bool, sheet: OrderFilterSheet, focus: AccessibilityFocusState<Bool>.Binding
    ) -> some View {
        let open = config.sheet == sheet
        let probe = "orders.filter.\(sheet.rawValue)"
        return Button {
            config.sheet = sheet
        } label: {
            OrderFilterLabel(label: label, chosen: chosen, probe: probe)
        }
        .buttonStyle(OrderChipButtonStyle())
        .disabled(snapshot.blocked)
        .couliProbe(probe + ".hit", role: "hit")
        .accessibilityFocused(focus)
        .accessibilityValue(Text(verbatim: texts.text(open ? OrderKeys.expanded : OrderKeys.collapsed)))
        .accessibilityIdentifier(probe)
    }
}

/// 下拉按钮的外观：等宽（占满分到的三分之一）、最小高 44、白底圆角 12；文字居中可换行，下箭头 16。
struct OrderFilterLabel: View {
    let label: String
    let chosen: Bool
    let probe: String

    var body: some View {
        HStack(alignment: .center, spacing: CouliSpacing.s1) {
            Text(verbatim: label)
                .couliFont(.footnote, weight: chosen ? .couliSemibold : .regular)
                .foregroundColor(chosen ? CouliColor.brandEmphasis : CouliColor.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            CouliIconView(.chevronDown, size: CouliComponentMetric.iconInline, relativeTo: .footnote)
                .foregroundColor(chosen ? CouliColor.brandEmphasis : CouliColor.textSecondary)
                .fixedSize()
                .couliProbe(probe + ".chevron", role: "icon")
        }
        .padding(.horizontal, CouliSpacing.s2)
        .padding(.vertical, CouliSpacing.s1)
        .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                .fill(chosen ? CouliColor.brandSubtle : CouliColor.backgroundSurface)
        )
        .couliProbe(probe + ".label", role: "chip")
        .contentShape(Rectangle())
    }
}

/// 胶囊按钮的按下态：只降低不透明度（命中扩展区不画按下底色，视觉框不变）。
struct OrderChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

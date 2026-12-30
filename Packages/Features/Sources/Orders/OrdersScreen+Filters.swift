import DesignSystem
import Generated
import OrderCore
import SwiftUI

/// 筛选行（第 4 批新稿）：三个下拉（放得下时一行等宽，放不下时整项换行）——状态、平台、月份均用系统菜单单选。
/// 视觉白底圆角 12、14 字 + 下箭头，已选非默认值时浅强调底 + 强调色 600；最小高 44（命中区即视觉框）；大字号下整项换行、不截断。
extension OrdersScreen {
    /// 放得下时照稿一行三等分；三等分会把某项挤得过窄（大字号、窄屏）时改用 `CouliFlowLayout` 整项换行，
    /// 每项按自己的单行宽度排、取值和箭头完整（界面规则总则 §2 L1）；单项比整行还宽时才在框内换行。
    var filterRow: some View {
        OrderFilterRowLayout(spacing: CouliSpacing.s2) { filterItems }
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder var filterItems: some View {
        statusMenu
        filterButton(
            label: snapshot.query.platform.map { texts.text("platform." + $0) }
                ?? texts.text(OrderKeys.allPlatforms),
            chosen: snapshot.query.platform != nil, sheet: .platform, focus: $platformFocused
        )
        filterButton(label: monthLabel, chosen: snapshot.query.month != nil, sheet: .month, focus: $monthFocused)
    }

    /// 提示只列实际选择的下拉项。搜索框内的订单号不重复放进空态。
    var filterSummary: String? {
        let query = snapshot.query
        let values = [
            query.group == OrderQuery.all ? nil : texts.text(OrderKeys.groupPrefix + query.group),
            query.platform.map { texts.text("platform." + $0) },
            query.month == nil ? nil : monthLabel,
        ].compactMap(\.self).filter { !$0.isEmpty }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    /// 服务端使用游标分页，未读完时只说明排序依据，不把已加载条数当成总数。
    var filterActions: some View {
        let complete = snapshot.nextCursor == nil && snapshot.pageError == nil && !snapshot.loadingMore
        let caption = complete ? texts.format(OrderKeys.filterSummary, ["n": String(snapshot.items.count)])
            : texts.text(OrderKeys.monthNote)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: CouliSpacing.s2) {
                filterCaption(caption).fixedSize()
                Spacer(minLength: 0)
                resetFilters(kind: .text).fixedSize()
            }
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                filterCaption(caption)
                resetFilters(kind: .text)
            }
        }
    }

    private func filterCaption(_ title: String) -> some View {
        Text(verbatim: title)
            .couliFont(.footnote)
            .foregroundColor(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("orders.filter.summary")
    }

    private func resetFilters(kind: CouliButtonKind) -> some View {
        CouliButton(texts.text(OrderKeys.filterClear), kind: kind, size: .compact, isEnabled: !snapshot.blocked) {
            searchFocused = false
            controller.clearFilters()
        }
        .accessibilityIdentifier("orders.filter.clear")
    }

    var emptyFilterActions: some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s3, verticalSpacing: CouliSpacing.s2) {
            if snapshot.query.hasFilters {
                resetFilters(kind: .secondary)
            }
            if snapshot.query.keyword != nil {
                CouliButton(texts.pick(OrderKeys.searchClearAction, or: OrderKeys.searchClear), kind: .secondary,
                            size: .compact, isEnabled: !snapshot.blocked) {
                    searchFocused = false
                    controller.clearSearch()
                }
                .accessibilityIdentifier("orders.empty.clearSearch")
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// 状态下拉：选项与原分组胶囊同一组取值、同一标识（orders.group.<group>），选中项带对勾；42901 禁用期整个下拉置灰。
    var statusMenu: some View {
        let current = snapshot.query.group
        let label = current == OrderQuery.all
            ? texts.pick(OrderKeys.allStatus, or: OrderKeys.groupPrefix + OrderQuery.all)
            : texts.text(OrderKeys.groupPrefix + current)
        return Menu {
            // 选中勾与「已选中」读法由系统 Picker 给
            Picker(selection: Binding(get: { current }, set: { controller.setGroup($0) })) {
                ForEach(OrderQuery.groups, id: \.self) { group in
                    Text(verbatim: texts.text(OrderKeys.groupPrefix + group))
                        .accessibilityIdentifier("orders.group.\(group)")
                        .tag(group)
                }
            } label: {
                Text(verbatim: label)
            }
            .pickerStyle(.inline)
            .labelsHidden()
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

    /// 平台和月份分别单选，可与已提交的搜索词和状态叠加。选择后仍由执行器核对身份与禁用期。
    func filterButton(
        label: String, chosen: Bool, sheet: OrderFilterSheet, focus: AccessibilityFocusState<Bool>.Binding
    ) -> some View {
        let probe = "orders.filter.\(sheet.rawValue)"
        let stateLabel = texts.text(config.sheet == sheet ? OrderKeys.expanded : OrderKeys.collapsed)
        let current = sheet == .platform ? snapshot.query.platform : snapshot.query.month
        let round = snapshot.query.round
        let selection = Binding<String?>(get: { current }, set: { value in
            guard value != current, !config.invalidated, controller.snapshot.query.round == round else { return }
            switch sheet {
            case .platform:
                controller.setPlatform(value)
            case .month:
                controller.setMonth(value)
            }
        })
        return Menu {
            if sheet == .month {
                Section {
                    filterPicker(sheet, label: label, selection: selection)
                } header: {
                    Text(verbatim: texts.text(OrderKeys.monthNote))
                }
            } else {
                filterPicker(sheet, label: label, selection: selection)
            }
        } label: {
            OrderFilterLabel(label: label, chosen: chosen, probe: probe)
        }
        .menuOrder(.fixed)
        .disabled(snapshot.blocked)
        .couliProbe(probe + ".hit", role: "hit")
        .accessibilityFocused(focus)
        .accessibilityValue(Text(verbatim: stateLabel))
        .accessibilityIdentifier(probe)
    }

    private func filterPicker(_ sheet: OrderFilterSheet, label: String, selection: Binding<String?>) -> some View {
        let values = sheet == .platform
            ? OrderPlatformOptions.platforms
            : OrderMonthOptions.months(snapshot.earliestVisibleDate, nowMs: config.now())
        let options: [String?] = [nil] + values
        return Picker(selection: selection) {
            ForEach(options, id: \.self) { option in
                optionLabel(sheet, option)
                    .accessibilityIdentifier("orders.option.\(option ?? "all")")
                    .tag(option)
            }
        } label: {
            Text(verbatim: label)
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    @ViewBuilder private func optionLabel(_ sheet: OrderFilterSheet, _ option: String?) -> some View {
        if sheet == .platform, let option {
            let name = Text(verbatim: texts.text("platform." + option))
            Label { name } icon: {
                PlatformIcon.menuImage(for: option)
            }
            .accessibilityLabel(name)
        } else if let parts = option.flatMap(OrderFormat.monthParts) {
            Text(verbatim: texts.format(OrderKeys.monthItem, ["year": parts.year, "month": parts.month]))
        } else {
            Text(verbatim: texts.text(sheet == .platform ? OrderKeys.allPlatforms : OrderKeys.allMonths))
        }
    }
}

/// 筛选行布局：默认等宽多列（每列宽 =（总宽 − 间距）÷ 列数，行高取各项在该列宽下的最高值，各项撑满本列）；
/// 只要有一项在列宽下比它单行时高出一半以上（小字号时允许框内折成两行，大字号时一折行就超），整行改交 `CouliFlowLayout`
/// 整项换行。理想宽度（没给宽度时）按「最宽那项的单行宽 × 列数」报。
struct OrderFilterRowLayout: Layout {
    var spacing: CGFloat
    /// 列宽下的高度 ÷ 单行高度的上限（超过即视为挤压，改整项换行）。
    private static let squeezeLimit: CGFloat = 1.5

    private var flow: CouliFlowLayout {
        CouliFlowLayout(horizontalSpacing: spacing, verticalSpacing: spacing)
    }

    private func columnWidth(_ width: CGFloat, _ count: Int) -> CGFloat {
        max((width - spacing * CGFloat(max(count - 1, 0))) / CGFloat(max(count, 1)), 0)
    }

    private func fitsColumns(_ subviews: Subviews, column: CGFloat) -> Bool {
        subviews.allSatisfy { subview in
            let single = subview.sizeThatFits(.unspecified)
            guard single.width > column else { return true }
            let wrapped = subview.sizeThatFits(ProposedViewSize(width: column, height: nil))
            return wrapped.height <= single.height * Self.squeezeLimit
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        guard let width = proposal.width, width.isFinite else {
            let singles = subviews.map { $0.sizeThatFits(.unspecified) }
            let widest = singles.map(\.width).max() ?? 0
            let count = CGFloat(subviews.count)
            return CGSize(width: widest * count + spacing * (count - 1), height: singles.map(\.height).max() ?? 0)
        }
        let column = columnWidth(width, subviews.count)
        guard fitsColumns(subviews, column: column) else {
            return flow.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
        }
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let column = columnWidth(bounds.width, subviews.count)
        guard fitsColumns(subviews, column: column) else {
            flow.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &cache)
            return
        }
        for (index, subview) in subviews.enumerated() {
            subview.place(
                at: CGPoint(x: bounds.minX + CGFloat(index) * (column + spacing), y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: column, height: bounds.height)
            )
        }
    }
}

/// 下拉按钮的外观：一行等宽时占满分到的三分之一（换行时按自身宽度）、最小高 44、白底圆角 12；文字居中可换行，下箭头 16。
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

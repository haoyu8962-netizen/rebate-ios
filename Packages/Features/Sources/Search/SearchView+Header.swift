import DesignSystem
import SwiftUI

/// 搜索页头部：系统粘贴、平台 Tab、排序、筛选（A11yHitSearch：命中区都不小于 44pt）。
extension SearchView {
    /// 系统粘贴成功提示占用导航栏，输入时把提交放在同一行，避免提示遮住操作。
    var inputActions: some View {
        HStack(spacing: 0) {
            if !page.input.isEmpty {
                submitButton
            } else if snapshot.phase == .idle, !page.basicMode {
                page.fieldPaste
            }
        }
        .padding(.horizontal, CouliSpacing.s4)
        .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum, alignment: .trailing)
        .background(CouliColor.backgroundSurface)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var submitButton: some View {
        CouliButton(texts.text(SearchKeys.submit), kind: snapshot.phase == .idle ? .primary : .text, size: .compact,
                    isEnabled: !snapshot.blocked && !page.recognizing,
                    horizontalPadding: typeSize.isAccessibilitySize ? CouliSpacing.s2 : nil) {
            submit()
        }
        .fixedSize()
        .accessibilityIdentifier("search.submit")
    }

    var header: some View {
        VStack(spacing: 0) {
            if !snapshot.tabs.isEmpty, snapshot.phase != .idle {
                HStack(spacing: CouliSpacing.s2) {
                    tabsRow
                    if !page.input.isEmpty {
                        submitButton
                    }
                }
                .padding(.horizontal, CouliSpacing.s4)
                .padding(.bottom, CouliSpacing.s2)
            }
            if snapshot.phase != .idle, snapshot.phase != .unavailable, !scrollsFilters {
                filterRow
            }
        }
        .background(CouliColor.backgroundSurface.ignoresSafeArea(edges: .top))
        // 头部（Tab、排序、筛选）字号封顶在辅助字号第 2 档（≈200%，与 DS NavBar 同一做法，03 §10.4），
        // 极大字号下将筛选移到滚动区，结果卡片不封顶。
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    /// 平台切换：系统分段控件（界面规则 ios.md §1「分段」），强调色只经 tint。
    /// 系统分段每段只能放文字或图片之一（UISegmentedControl 限制），平台图标是自定义视图放不进去，所以每段只放平台名。
    /// 换段仍走 `controller.selectTab`（限流中整组禁用；已选中、不可用时控制器自己忽略）。
    private var tabsRow: some View {
        Picker(selection: tabSelection) {
            ForEach(snapshot.tabs, id: \.self) { platform in
                Text(verbatim: texts.text(SearchErrorText.platformKey(platform)))
                    .accessibilityIdentifier("search.tab.\(platform)")
                    .tag(String?.some(platform))
            }
        } label: {
            Text(verbatim: texts.text(SearchKeys.tabsLabel))
        }
        .pickerStyle(.segmented)
        .tint(CouliColor.brandEmphasis)
        .disabled(snapshot.blocked)
        .frame(minHeight: CouliHitTarget.minimum)
        .accessibilityIdentifier("search.tabs")
    }

    private var tabSelection: Binding<String?> {
        Binding(
            get: { snapshot.platform },
            set: { platform in
                guard let platform else { return }
                controller.selectTab(platform)
            }
        )
    }

    /// 共用画板「筛选与排序」：系统菜单一次只选一项，取值和执行器沿用接口支持的排序。
    private var sortMenu: some View {
        let current = texts.text(SearchKeys.sort(snapshot.sort))
        let selection = Binding(
            get: { snapshot.sort },
            set: { sort in
                guard !snapshot.blocked, sort != snapshot.sort else { return }
                controller.selectSort(sort)
            }
        )
        return Menu {
            Picker(selection: selection) {
                ForEach(SearchSorts.all, id: \.self) { sort in
                    Text(verbatim: texts.text(SearchKeys.sort(sort))).tag(sort)
                }
            } label: {
                Text(verbatim: current)
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: CouliSpacing.s1) {
                Text(verbatim: current)
                    .couliFont(.footnote, weight: .couliSemibold)
                    .fixedSize(horizontal: false, vertical: true)
                CouliIconView(.chevronDown, size: CouliComponentMetric.iconSmall, relativeTo: .footnote)
                    .accessibilityHidden(true)
            }
            .foregroundColor(CouliColor.textPrimary)
            .couliHitTarget()
        }
        .disabled(snapshot.blocked)
        .accessibilityLabel(Text(verbatim: current))
        .accessibilityIdentifier("search.sort.menu")
        .accessibilityShowsLargeContentViewer { Text(verbatim: current) }
    }

    private var couponFilter: Binding<Bool> {
        Binding(
            get: { snapshot.hasCoupon },
            set: { value in
                guard !snapshot.blocked, value != snapshot.hasCoupon else { return }
                controller.setFilters(hasCoupon: value, minFen: snapshot.priceMinFen, maxFen: snapshot.priceMaxFen)
            }
        )
    }

    /// 小屏辅助字号下，常驻筛选和底部说明会挤掉清除按钮。按字号决定位置，避免根据结果区高度反复换位。
    var scrollsFilters: Bool {
        typeSize >= .accessibility3 && [.loading, .empty, .content].contains(snapshot.phase)
    }

    var filterRow: some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
            sortMenu
            FilterChip(title: texts.text(SearchKeys.filterCoupon), isOn: couponFilter)
                .disabled(snapshot.blocked)
                .accessibilityIdentifier("search.filter.coupon")
            FilterChip(
                title: priceChipTitle,
                selected: snapshot.priceMinFen != nil || snapshot.priceMaxFen != nil,
                showsChevron: true,
                action: openPriceSheet
            )
            .disabled(snapshot.blocked)
            .accessibilityFocused($priceChipFocused)
            .accessibilityIdentifier("search.filter.price")
            if supportsGrid, !snapshot.items.isEmpty || !snapshot.fallbackItems.isEmpty {
                layoutToggle
            }
        }
        .padding(.horizontal, scrollsFilters ? 0 : CouliSpacing.s4)
        .padding(.bottom, CouliSpacing.s1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var priceChipTitle: String {
        let min = snapshot.priceMinFen.map { CouliFormat.money(fen: $0) }
        let max = snapshot.priceMaxFen.map { CouliFormat.money(fen: $0) }
        switch (min, max) {
        case let (min?, max?):
            return texts.format(SearchKeys.filterPriceRange, ["min": min, "max": max])
        case let (min?, nil):
            return texts.format(SearchKeys.filterPriceMinOnly, ["min": min])
        case let (nil, max?):
            return texts.format(SearchKeys.filterPriceMaxOnly, ["max": max])
        default:
            return texts.text(SearchKeys.filterPrice)
        }
    }
}

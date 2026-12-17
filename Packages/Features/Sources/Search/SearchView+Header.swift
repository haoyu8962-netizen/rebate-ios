import DesignSystem
import SwiftUI

/// 搜索页头部：搜索栏、平台 Tab、排序、筛选（A11yHitSearch：命中区都不小于 44pt）。
extension SearchView {
    var header: some View {
        VStack(spacing: 0) {
            searchBar
            if !snapshot.tabs.isEmpty, snapshot.phase != .idle {
                tabsRow
            }
            if snapshot.phase != .idle, snapshot.phase != .unavailable {
                sortRow
                filterRow
            }
        }
        .background(CouliColor.backgroundSurface.ignoresSafeArea(edges: .top))
        // 头部（搜索框、Tab、排序、筛选）字号封顶在辅助字号第 2 档（≈200%，与 DS NavBar 同一做法，03 §10.4），
        // 最大辅助字号下结果区仍占屏幕大半；结果卡片不封顶。
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var searchBar: some View {
        HStack(spacing: CouliSpacing.s2) {
            Button(action: config.onBack) {
                CouliIconView(.back)
                    .foregroundColor(CouliColor.textPrimary)
                    .couliHitTarget()
            }
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
            .accessibilityLabel(Text(verbatim: texts.text(SearchKeys.back)))
            .accessibilityIdentifier("search.back")
            searchField
            CouliButton(texts.text(SearchKeys.submit), kind: .primary, size: .compact, isEnabled: !snapshot.blocked) {
                submit()
            }
            .fixedSize()
            .accessibilityIdentifier("search.submit")
        }
        .padding(.leading, CouliSpacing.s1)
        .padding(.trailing, CouliSpacing.s4)
        .padding(.vertical, CouliSpacing.s2)
    }

    private var searchField: some View {
        HStack(spacing: CouliSpacing.s2) {
            CouliIconView(.search, size: CouliSpacing.s5)
                .foregroundColor(CouliColor.textSecondary)
                .accessibilityHidden(true)
            TextField(text: $page.input) {
                Text(verbatim: texts.text(SearchKeys.placeholder))
            }
            .couliFont(.body)
            .foregroundColor(CouliColor.textPrimary)
            .focused($fieldFocused)
            .submitLabel(.search)
            .onSubmit(submit)
            .accessibilityIdentifier("search.field")
            if !page.input.isEmpty {
                Button {
                    page.input = ""
                    fieldFocused = true
                } label: {
                    CouliIconView(.close, size: CouliComponentMetric.iconInline)
                        .foregroundColor(CouliColor.textSecondary)
                        .couliHitTarget()
                }
                .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
                .padding(.vertical, -CouliSpacing.s1)
                .accessibilityLabel(Text(verbatim: texts.text(SearchKeys.clear)))
                .accessibilityIdentifier("search.clear")
            }
        }
        .padding(.leading, CouliSpacing.s3)
        .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                .strokeBorder(CouliColor.borderControl, lineWidth: 1)
        )
    }

    /// 平台 Tab（稿 shops4）：浅底圆角容器内等宽分段，图标 + 平台名，选中项白底品牌色。平台多到放不下时横向滚动。
    private var tabsRow: some View {
        ViewThatFits(in: .horizontal) {
            tabItems(fill: true)
            ScrollView(.horizontal, showsIndicators: false) { tabItems(fill: false) }
        }
        .padding(CouliSpacing.s1)
        .background(
            CouliColor.backgroundCanvas,
            in: RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous)
        )
        .padding(.horizontal, CouliSpacing.s4)
        .padding(.bottom, CouliSpacing.s2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: texts.text(SearchKeys.tabsLabel)))
    }

    private func tabItems(fill: Bool) -> some View {
        HStack(spacing: CouliSpacing.s1) {
            ForEach(snapshot.tabs, id: \.self) { platform in
                tabButton(platform, fill: fill)
            }
        }
    }

    private func tabButton(_ platform: String, fill: Bool) -> some View {
        let selected = platform == snapshot.platform
        let shape = RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
        return Button {
            controller.selectTab(platform)
        } label: {
            HStack(spacing: CouliSpacing.s2) {
                PlatformIcon(platformCode: platform, size: .select)
                    .accessibilityHidden(true)
                Text(verbatim: texts.text(SearchErrorText.platformKey(platform)))
                    .couliFont(.footnote, weight: selected ? .couliSemibold : .regular)
                    .foregroundColor(selected ? CouliColor.brandEmphasis : CouliColor.textPrimary)
                    .fixedSize()
            }
            .padding(.horizontal, CouliSpacing.s3)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: CouliHitTarget.minimum)
            .background(selected ? CouliColor.backgroundSurface : Color.clear, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.button))
        .disabled(snapshot.blocked)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("search.tab.\(platform)")
    }

    private var sortRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: CouliSpacing.s1) {
                ForEach(SearchSorts.all, id: \.self) { sort in
                    let selected = sort == snapshot.sort
                    Button {
                        controller.selectSort(sort)
                    } label: {
                        Text(verbatim: texts.text(SearchKeys.sort(sort)))
                            .couliFont(.footnote, weight: selected ? .couliSemibold : .regular)
                            .foregroundColor(selected ? CouliColor.textPrimary : CouliColor.textSecondary)
                            .fixedSize()
                            .padding(.horizontal, CouliSpacing.s3)
                            .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                    }
                    .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
                    .disabled(snapshot.blocked)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .accessibilityIdentifier("search.sort.\(sort)")
                }
            }
            .padding(.horizontal, CouliSpacing.s2)
        }
    }

    private var filterRow: some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: 0) {
            FilterChip(title: texts.text(SearchKeys.filterCoupon), selected: snapshot.hasCoupon, showsChevron: false) {
                controller.setFilters(
                    hasCoupon: !snapshot.hasCoupon, minFen: snapshot.priceMinFen, maxFen: snapshot.priceMaxFen
                )
            }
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
        .padding(.horizontal, CouliSpacing.s4)
        .padding(.bottom, CouliSpacing.s1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var priceChipTitle: String {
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

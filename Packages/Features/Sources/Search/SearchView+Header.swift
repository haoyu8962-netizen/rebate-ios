import DesignSystem
import SwiftUI

/// 搜索页头部：搜索栏、平台 Tab、排序、筛选（A11yHitSearch：命中区都不小于 44pt）。
extension SearchView {
    var inputSuggestions: some View {
        SearchHistoryView(
            texts: texts, history: history, canSearch: !snapshot.tabs.isEmpty && !snapshot.blocked && !page.pasteBusy,
            input: page.input, isPrivateInput: page.isPrivateInput, hotWords: hotWords,
            terms: page.keywordSuggestions(hotWords?.keywords ?? []),
            start: startOptions, field: $fieldFocused, onCancel: cancelEdit
        ) { keyword in
            guard !page.departed, !page.pasteBusy, !snapshot.blocked, !page.isPrivateInput,
                  !page.containsLink(keyword), entries?.isVisible() ?? true else { return }
            page.input = keyword
            submit()
        }
    }

    private var editing: Bool {
        snapshot.phase != .unavailable && (editingResults || (snapshot.phase == .idle && !page.input.isEmpty))
    }

    var header: some View {
        HStack(spacing: CouliSpacing.s2) {
            leadingAction
            if snapshot.phase == .unavailable {
                Spacer(minLength: 0)
            } else {
                searchField
                if !page.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(action: submit) {
                        Text(verbatim: texts.text(SearchKeys.submit))
                            .couliFont(.body, weight: .couliSemibold)
                            .fixedSize()
                            .couliHitTarget()
                    }
                    .tint(CouliColor.textLink)
                    .disabled(!page.canSubmit)
                    .accessibilityIdentifier("search.submit")
                }
            }
        }
        .padding(.leading, CouliSpacing.s1)
        .padding(.trailing, CouliSpacing.s4)
        .padding(.vertical, CouliSpacing.s2)
        .background(CouliColor.backgroundSurface.ignoresSafeArea(edges: .top))
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    @ViewBuilder var resultControls: some View {
        if snapshot.phase != .idle, snapshot.phase != .unavailable {
            VStack(spacing: 0) {
                if !snapshot.tabs.isEmpty {
                    tabsRow
                }
                filterRow
            }
            .background(CouliColor.backgroundSurface)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
    }

    private var leadingAction: some View {
        Button {
            if editing {
                cancelEdit()
            } else {
                config.onBack()
            }
        } label: {
            if editing {
                Text(verbatim: texts.text(SearchKeys.cancel))
                    .couliFont(.body)
                    .fixedSize()
                    .couliHitTarget()
            } else {
                CouliIconView(.back)
                    .foregroundColor(CouliColor.textPrimary)
                    .couliHitTarget()
            }
        }
        .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
        .accessibilityLabel(Text(verbatim: texts.text(editing ? SearchKeys.cancel : SearchKeys.back)))
        .accessibilityIdentifier(editing ? "search.cancel" : "search.back")
    }

    /// 只更新通用搜索空框的提示，平台专区、粘贴、纠错和结果改词沿用原提示。
    private var defaultSearchWord: String? {
        guard page.allowsPaste, !page.departed, page.initialPlatform == nil,
              page.input.isEmpty, !page.isPrivateInput, !page.pasteBusy, !editingResults,
              page.correctionPlatform == nil, page.correctionProductKey == nil,
              snapshot.phase == .idle, snapshot.keyword.isEmpty, snapshot.notice == nil, !snapshot.blocked,
              let platform = snapshot.platform, platform == defaultWordPlatform, snapshot.tabs.contains(platform),
              let hotWords, hotWords.isCurrent(), let word = hotWords.defaultWord, !page.containsLink(word)
        else { return nil }
        return word
    }

    private var searchField: some View {
        let label = texts.text(page.allowsPaste ? SearchKeys.placeholder : SearchKeys.basicPlaceholder)
        let defaultWord = defaultSearchWord
        return HStack(spacing: CouliSpacing.s1) {
            CouliIconView(.search, size: CouliSpacing.s5)
                .foregroundColor(CouliColor.textSecondary)
                .accessibilityHidden(true)
            TextField(text: $page.input) {
                Text(verbatim: defaultWord ?? label)
            }
            .couliFont(.body)
            .foregroundColor(CouliColor.textPrimary)
            .focused($fieldFocused)
            .onChange(of: page.focusInputRequest) { _ in fieldFocused = true }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .submitLabel(.search)
            .onSubmit(submit)
            .disabled(page.pasteBusy)
            .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityIdentifier("search.field")
            if page.pasteBusy {
                ProgressView()
                    .accessibilityLabel(Text(verbatim: texts.text(SearchKeys.loading)))
                    .accessibilityIdentifier("search.paste.progress")
                    .couliHitTarget()
            } else if !page.input.isEmpty {
                Button {
                    page.input = ""
                    fieldFocused = true
                } label: {
                    CouliIconView(.close, size: CouliComponentMetric.iconInline)
                        .foregroundColor(CouliColor.textSecondary)
                        .couliHitTarget()
                }
                .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
                .accessibilityLabel(Text(verbatim: texts.text(SearchKeys.clear)))
                .accessibilityIdentifier("search.clear")
            } else if snapshot.phase == .idle, snapshot.notice == nil, page.allowsPaste {
                page.fieldPaste
            }
        }
        .padding(.leading, CouliSpacing.s3)
        .padding(.trailing, CouliSpacing.s1)
        .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
        .background(CouliColor.backgroundMuted, in: RoundedRectangle(cornerRadius: CouliRadius.button))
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
        .padding(.horizontal, CouliSpacing.s4)
        .padding(.bottom, CouliSpacing.s2)
        .accessibilityIdentifier("search.tabs")
    }

    private var tabSelection: Binding<String?> {
        Binding(
            get: { snapshot.platform },
            set: { platform in
                guard let platform else { return }
                page.switchPlatform(to: platform)
            }
        )
    }

    private var sortMenu: some View {
        Menu {
            ForEach(SearchSorts.all, id: \.self) { sort in
                Button {
                    controller.selectSort(sort)
                } label: {
                    let title = texts.text(SearchKeys.sort(sort))
                    if sort == snapshot.sort {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(verbatim: title)
                    }
                }
                .accessibilityIdentifier("search.sort.option.\(sort)")
            }
        } label: {
            HStack(spacing: CouliSpacing.s1) {
                Text(verbatim: texts.text(SearchKeys.sort(snapshot.sort)))
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down")
                    .accessibilityHidden(true)
            }
            .couliFont(.footnote, weight: .couliSemibold)
            .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
        }
        .tint(CouliColor.textPrimary)
        .disabled(snapshot.blocked)
        .accessibilityAddTraits(.isSelected)
        .accessibilityIdentifier("search.sort.\(snapshot.sort)")
    }

    private var filterRow: some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: 0) {
            sortMenu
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

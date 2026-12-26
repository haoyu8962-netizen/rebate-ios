import DesignSystem
import SwiftUI
import UIKit

/// 不读取组合文字，只在提交瞬间检查本页输入框是否还有未上屏的候选。
/// 弱引用不会延长系统控件或其内容的生命周期。
@MainActor
final class SearchComposition {
    weak var field: UITextField?

    var isComposing: Bool {
        field?.markedTextRange != nil
    }
}

/// 搜索页头部：搜索栏、平台 Tab、排序、筛选（A11yHitSearch：命中区都不小于 44pt）。
extension SearchView {
    /// 窄屏和放大字号把系统控件放在框下，避免挤掉占位提示。输入框本身保持同一身份。
    private var pasteBelowField: Bool {
        typeSize.isAccessibilitySize || (searchRowWidth > 0 && searchRowWidth < minimumInlineWidth)
    }

    var header: some View {
        VStack(spacing: 0) {
            searchBar
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { searchRowWidth = $0 }
            if snapshot.phase == .idle, page.input.isEmpty, !page.basicMode, pasteBelowField {
                page.fieldPaste
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, CouliSpacing.s4)
            }
            if !snapshot.tabs.isEmpty, snapshot.phase != .idle {
                tabsRow
            }
            if snapshot.phase != .idle, snapshot.phase != .unavailable {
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
            if snapshot.phase != .unavailable {
                searchField
                    .disabled(page.recognizing)
                if !page.input.isEmpty {
                    submitButton
                }
            } else {
                Spacer()
            }
        }
        .padding(.leading, CouliSpacing.s1)
        .padding(.trailing, CouliSpacing.s4)
        .padding(.vertical, CouliSpacing.s2)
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

    private var searchField: some View {
        HStack(spacing: CouliSpacing.s2) {
            // 辅助字号下给输入内容让出空间，返回、清除和提交仍保留完整触摸范围。
            if !typeSize.isAccessibilitySize {
                CouliIconView(.search, size: CouliSpacing.s5)
                    .foregroundColor(CouliColor.textSecondary)
                    .accessibilityHidden(true)
            }
            TextField(text: $page.input) {
                Text(verbatim: currentWords?.defaultWord ?? texts
                    .text(page.basicMode ? "basic.search.placeholder" : SearchKeys.placeholder))
            }
            .couliFont(.body)
            .foregroundColor(CouliColor.textPrimary)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .focused($fieldFocused)
            .submitLabel(.search)
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidChangeNotification)) { note in
                guard fieldFocused, let field = note.object as? UITextField, field.isFirstResponder else { return }
                composition.field = field
            }
            .onChange(of: fieldFocused) { focused in
                if !focused {
                    composition.field = nil
                }
            }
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
            } else if snapshot.phase == .idle, !page.basicMode, !pasteBelowField {
                page.fieldPaste
                    .padding(.trailing, CouliSpacing.s1)
            }
        }
        .padding(.leading, CouliSpacing.s3)
        .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                .strokeBorder(CouliColor.borderControl, lineWidth: 1)
        )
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

    private var filterRow: some View {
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

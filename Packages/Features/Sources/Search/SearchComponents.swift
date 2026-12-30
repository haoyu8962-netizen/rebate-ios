import DesignSystem
import ProductSearch
import SwiftUI

/// 排序项（契约 SortCode 的顺序；BR-PRICE-18 的名称在草稿表）。
enum SearchSorts {
    static let all = ["relevance", "sales_desc", "final_price_asc", "rebate_desc"]
}

/// 页底口径说明的键（BR-PRICE-03、09、17；共性 13、25）。合并规则在 DesignSystem 的 `ProductDisclaimers`，首页商品卡同用一份
/// （APP-11 P2）：混排时价格句只放 price_basis.general，有普通返利金额时追加 rebate_estimate，价格句在前。
enum SearchDisclaimers {
    static let rebateEstimate = ProductDisclaimers.rebateEstimate

    static func footerKeys(_ items: [[String: Any]]) -> [String] {
        ProductDisclaimers.footerKeys(items)
    }
}

/// 大屏（最小宽度 ≥ 600pt，03 §10.4）：结果列表限宽并水平居中。
enum SearchLayout {
    static let maxContentWidth: CGFloat = 600
    /// 每屏底部口径说明区的最大高度（约屏高的五分之一；放不下时区内滚动）。
    static let footerMaxHeight: CGFloat = 160
    /// 窄屏（< 375pt）说明区留 4 行，其余 3 行。
    static let narrowWidth: CGFloat = 375

    /// 说明区高度（共性 21）：只由屏宽与字号（每行高）决定，与当前显示哪几句无关。
    static func footerHeight(width: CGFloat, lineHeight: CGFloat) -> CGFloat {
        let lines: CGFloat = width < narrowWidth ? 4 : 3
        let content = lines * lineHeight + (lines - 1) * CouliSpacing.s1
        return min(content + CouliSpacing.s2 * 2 + CouliSpacing.s1, footerMaxHeight)
    }
}

/// 结果顶部的提示条（search_disabled、缓存降级）。
struct NoticeBar: View {
    let text: String
    let icon: CouliIcon

    var body: some View {
        HStack(alignment: .top, spacing: CouliSpacing.s2) {
            CouliIconView(icon, size: CouliComponentMetric.iconInline, relativeTo: .footnote)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .couliFont(.footnote)
        .foregroundColor(CouliColor.textPrimary)
        .padding(CouliSpacing.s3)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous).fill(CouliColor.backgroundMuted)
        )
        .accessibilityElement(children: .combine)
    }
}

/// 筛选胶囊：视觉约 36 高，命中区 44（A11yHitSearch）。
struct FilterChip: View {
    let title: String
    let selected: Bool
    let showsChevron: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: CouliSpacing.s1) {
                if selected {
                    CouliIconView(.check, size: CouliComponentMetric.iconSmall, relativeTo: .footnote)
                        .accessibilityHidden(true)
                }
                Text(verbatim: title)
                    .fixedSize(horizontal: false, vertical: true)
                if showsChevron {
                    CouliIconView(.chevronDown, size: CouliComponentMetric.iconSmall, relativeTo: .footnote)
                        .accessibilityHidden(true)
                }
            }
            .couliFont(.footnote, weight: selected ? .couliSemibold : .regular)
            .foregroundColor(selected ? CouliColor.brandEmphasis : CouliColor.textPrimary)
            .padding(.horizontal, CouliSpacing.s3)
            .padding(.vertical, CouliSpacing.s2)
            .background(Capsule().fill(selected ? CouliColor.brandSubtle : CouliColor.backgroundSurface))
            .overlay(
                Capsule().strokeBorder(selected ? CouliColor.brandPrimary : CouliColor.borderSubtle, lineWidth: 1)
            )
            .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
            .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// 逐字输入只查当前页内存，历史在前，热词排重后接在后面。粘贴内容不参与匹配。
struct SearchHistoryView: View {
    let texts: SearchTexts
    @ObservedObject var history: SearchHistory
    let canSearch: Bool
    let input: String
    let isPrivateInput: Bool
    let hotWords: SearchHotWords?
    let terms: [String]
    let start: SearchStart?
    let field: FocusState<Bool>.Binding
    let onCancel: () -> Void
    let onPick: (String) -> Void
    @FocusState private var choice: String?
    @State private var clearingHistory = false

    static func matching(_ input: String, history: [String], hotWords: [String]) -> [String] {
        let prefix = SearchQuery.normalizeKeyword(input).lowercased()
        guard !prefix.isEmpty else { return [] }
        var seen: Set<String> = []
        let words = (history + hotWords).filter { word in
            let key = word.lowercased()
            return key.hasPrefix(prefix) && seen.insert(key).inserted
        }
        return Array(words.prefix(6))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                if input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if !history.keywords.isEmpty {
                        recent
                    }
                    if let start {
                        platforms(start)
                    }
                    if canSearch, !terms.isEmpty, let hotWords, hotWords.isCurrent() {
                        discovery(hotWords)
                    } else if let rank = start?.ranking {
                        discoveryHeading(rank)
                    }
                    if let start, !start.examples.isEmpty {
                        examples(start)
                    }
                } else if !isPrivateInput {
                    suggestions
                }
            }
            .frame(maxWidth: SearchLayout.maxContentWidth, alignment: .leading)
            .padding(CouliSpacing.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .alert(Text(verbatim: texts.text(SearchKeys.clearTitle)), isPresented: $clearingHistory) {
            Button(role: .cancel) {} label: { Text(verbatim: texts.text(SearchKeys.cancel)) }
            Button(role: .destructive) { history.clear() } label: {
                Text(verbatim: texts.text(SearchKeys.historyClear))
            }
        } message: {
            Text(verbatim: texts.text(SearchKeys.clearMessage))
        }
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            HStack {
                heading(SearchKeys.historyTitle)
                Spacer()
                CouliButton(texts.text(SearchKeys.historyClear), kind: .text, size: .compact) {
                    clearingHistory = true
                }
                .accessibilityIdentifier("search.history.clear")
            }
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                ForEach(history.keywords, id: \.self) { keyword in
                    FilterChip(title: keyword, selected: false, showsChevron: false) {
                        guard history.keywords.contains(keyword) else { return }
                        onPick(keyword)
                    }
                    .disabled(!canSearch)
                }
            }
        }
        .accessibilityIdentifier("search.history")
    }

    private func discovery(_ words: SearchHotWords) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            discoveryHeading(start?.ranking)
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                ForEach(terms.indices, id: \.self) { index in
                    let word = terms[index]
                    FilterChip(title: word, selected: false, showsChevron: false) {
                        guard hotWords === words, words.isCurrent() else { return }
                        onPick(word)
                    }
                    .accessibilityIdentifier("search.hotWord.\(index)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("search.hotWords")
    }

    private var suggestions: some View {
        let matches = Self.matching(
            input, history: history.keywords, hotWords: hotWords?.isCurrent() == true ? terms : []
        )
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(matches.indices, id: \.self) { index in
                let word = matches[index]
                let recent = history.keywords.contains(word)
                let pick = {
                    guard canSearch, recent ? history.keywords.contains(word) : hotWords?.isCurrent() == true else {
                        return
                    }
                    onPick(word)
                }
                Button(action: pick) {
                    HStack(spacing: CouliSpacing.s3) {
                        Image(systemName: recent ? "clock" : "magnifyingglass")
                            .foregroundColor(CouliColor.textSecondary)
                            .accessibilityHidden(true)
                        Text(verbatim: word)
                            .couliFont(.body)
                            .foregroundColor(CouliColor.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .foregroundColor(CouliColor.textSecondary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: CouliHitTarget.minimum)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CouliPlainButtonStyle())
                .disabled(!canSearch)
                .accessibilityIdentifier("search.suggestion.\(index)")
                .modifier(SearchSuggestionKeys(
                    words: matches, index: index, focused: $choice, field: field, select: pick, cancel: onCancel
                ))
            }
        }
    }

    private func heading(_ key: String) -> some View {
        sectionHeading(texts.text(key))
    }
}

extension SearchView {
    /// 推荐列表不受筛选限制，清除条件也不能覆盖搜索词、平台或排序。
    @ViewBuilder var resultEmptyState: some View {
        let hasPrice = snapshot.priceMinFen != nil || snapshot.priceMaxFen != nil
        if hasPrice || snapshot.hasCoupon {
            let conditions = [
                snapshot.hasCoupon ? texts.text(SearchKeys.filterCoupon) : nil,
                hasPrice ? priceChipTitle : nil,
            ].compactMap(\.self).joined(separator: "\u{3001}")
            EmptyState(
                title: texts.text("search.empty_filtered.title"),
                message: texts.format("filter.current", ["conditions": conditions]),
                actionTitle: texts.text("filter.clear")
            ) {
                page.clearAppliedFilters()
            }
            .disabled(snapshot.blocked)
            .accessibilityIdentifier("search.empty")
        } else {
            EmptyState(
                title: texts.text(SearchKeys.emptyTitle),
                message: texts.text(SearchKeys.emptyMessage),
                actionTitle: texts.text("product.research")
            ) {
                editingResults = true
                fieldFocused = true
            }
            .accessibilityIdentifier("search.empty")
            agentForEmpty
        }
    }
}

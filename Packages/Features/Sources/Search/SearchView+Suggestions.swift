import DesignSystem
import ProductSearch
import SwiftUI

extension SearchView {
    var shouldLoadWords: Bool {
        !snapshot.tabs.isEmpty && !snapshot.blocked && (snapshot.phase == .idle || fieldFocused)
    }

    var currentWords: SearchHotWords? {
        guard shouldLoadWords, let hotWords, hotWords.isCurrent() else { return nil }
        return hotWords
    }

    func refreshWords() async {
        guard shouldLoadWords, currentWords == nil else { return }
        guard let result = await page.loadHotWords(), !Task.isCancelled, result.isCurrent() else { return }
        hotWords = result
    }

    private var suggestions: [String] {
        guard fieldFocused, !snapshot.blocked, !snapshot.tabs.isEmpty,
              page.input != snapshot.keyword else { return [] }
        return history.suggestions(prefix: page.input, hot: currentWords?.keywords ?? [])
    }

    @ViewBuilder var searchableContent: some View {
        let matches = suggestions
        if snapshot.phase == .idle, !page.input.isEmpty || page.recognizing {
            if !matches.isEmpty, !page.recognizing {
                suggestionRows(matches)
            } else {
                Color.clear.accessibilityHidden(true)
            }
        } else {
            // 搜索结果保持在视图树中，清空输入后还原原来的滚动位置。
            content
                .opacity(matches.isEmpty ? 1 : 0)
                .allowsHitTesting(matches.isEmpty)
                .accessibilityHidden(!matches.isEmpty)
                .overlay {
                    if !matches.isEmpty {
                        suggestionRows(matches)
                    }
                }
        }
    }

    private func suggestionRows(_ matches: [String]) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(matches.enumerated()), id: \.element) { index, value in
                    Button {
                        guard suggestions.contains(value) else { return }
                        pickKeyword(value)
                    } label: {
                        HStack(spacing: CouliSpacing.s2) {
                            CouliIconView(.search, size: CouliSpacing.s5)
                                .foregroundColor(CouliColor.textSecondary)
                                .accessibilityHidden(true)
                            Text(verbatim: value)
                                .couliFont(.body)
                                .foregroundColor(CouliColor.textPrimary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, CouliSpacing.s2)
                        .frame(maxWidth: .infinity, minHeight: CouliSpacing.s12, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
                    .accessibilityIdentifier("search.suggestion.\(index)")
                }
            }
            .padding(.horizontal, CouliSpacing.s4)
            .frame(maxWidth: SearchLayout.maxContentWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CouliColor.backgroundCanvas)
    }
}

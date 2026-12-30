import DesignSystem
import ProductSearch
import SwiftUI

/// 由 App 根据当前身份、路由和配置提供入口。AI 动作没有字符串参数，搜索词和粘贴原文都不跨模块传递。
@MainActor
public struct SearchEntryActions {
    public struct Link {
        let title: String
        let open: @MainActor () -> Void

        public init(_ title: String, open: @escaping @MainActor () -> Void) {
            self.title = title
            self.open = open
        }
    }

    public struct Ranking {
        let title: String
        let open: @MainActor (String) -> Void

        public init(_ title: String, open: @escaping @MainActor (String) -> Void) {
            self.title = title
            self.open = open
        }
    }

    let platformsTitle: String
    let ranking: Ranking?
    let examplesTitle: String
    let examples: [Link]
    let empty: Link?
    let isVisible: @MainActor () -> Bool

    public init(
        platformsTitle: String, ranking: Ranking? = nil, examplesTitle: String = "", examples: [Link] = [],
        empty: Link? = nil, isVisible: @escaping @MainActor () -> Bool
    ) {
        self.platformsTitle = platformsTitle
        self.ranking = ranking
        self.examplesTitle = examplesTitle
        self.examples = examples
        self.empty = empty
        self.isVisible = isVisible
    }
}

@MainActor
struct SearchStart {
    let heading: String
    let platforms: [String]
    let selected: String
    let select: (String) -> Void
    let ranking: SearchEntryActions.Link?
    let examplesTitle: String
    let examples: [SearchEntryActions.Link]
}

extension SearchView {
    /// 改词时清空输入框仍属于上一轮结果，不能在这里换平台或打开首页专区。
    private var atSearchStart: Bool {
        snapshot.phase == .idle && snapshot.keyword.isEmpty && !editingResults && !page.departed
            && page.input.isEmpty && !page.isPrivateInput && !page.pasteBusy && !snapshot.tabs.isEmpty
    }

    var startOptions: SearchStart? {
        guard atSearchStart, let selected = snapshot.platform, snapshot.tabs.contains(selected) else { return nil }
        let revision = page.inputRevision
        let current = { @MainActor in
            atSearchStart && page.inputRevision == revision && selected == snapshot.platform
                && (entries?.isVisible() ?? true)
        }
        let rank = entries?.ranking.map { ranking in
            SearchEntryActions.Link(ranking.title) {
                guard current() else { return }
                ranking.open(selected)
            }
        }
        return SearchStart(
            heading: entries?.platformsTitle ?? texts.text(SearchKeys.tabsLabel),
            platforms: snapshot.tabs,
            selected: selected,
            select: { platform in
                guard current(), !snapshot.blocked, snapshot.tabs.contains(platform) else { return }
                page.switchPlatform(to: platform)
                fieldFocused = true
            },
            ranking: rank,
            examplesTitle: entries?.examplesTitle ?? "",
            examples: (entries?.examples ?? []).map { example in
                SearchEntryActions.Link(example.title) {
                    guard current() else { return }
                    example.open()
                }
            }
        )
    }

    private var plainEmpty: Bool {
        snapshot.phase == .empty && !snapshot.hasCoupon && snapshot.priceMinFen == nil && snapshot.priceMaxFen == nil
            && !editingResults && !page.departed && !page.isPrivateInput && !page.pasteBusy
            && !page.showsPriceSheet && disclaimer == nil && !snapshot.tabs.isEmpty
    }

    @ViewBuilder var agentForEmpty: some View {
        if plainEmpty, let action = entries?.empty {
            let round = snapshot.queryRound
            CouliButton(action.title, kind: .secondary, fillsWidth: true, leadingIcon: .chat) {
                guard plainEmpty, snapshot.queryRound == round, entries?.isVisible() == true else { return }
                action.open()
            }
            .accessibilityIdentifier("search.empty.askAI")
        }
    }
}

extension SearchHistoryView {
    func discoveryHeading(_ rank: SearchEntryActions.Link?) -> some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s3, verticalSpacing: 0) {
            sectionHeading(texts.text(SearchKeys.hotWordsTitle))
            if let rank {
                CouliButton(rank.title, kind: .text, size: .compact, leadingIcon: .barChart, action: rank.open)
                    .accessibilityIdentifier("search.hotRank")
            }
        }
    }

    func platforms(_ start: SearchStart) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            sectionHeading(start.heading)
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                ForEach(start.platforms, id: \.self) { platform in
                    platformChoice(platform, start: start)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func platformChoice(_ platform: String, start: SearchStart) -> some View {
        let name = texts.text(SearchErrorText.platformKey(platform))
        let chosen = start.selected == platform
        return Button {
            start.select(platform)
        } label: {
            HStack(spacing: CouliSpacing.s1) {
                if PlatformIcon.hasBuiltinImage(platform) {
                    PlatformIcon(platformCode: platform, size: .select)
                        .accessibilityHidden(true)
                }
                Text(verbatim: name)
                    .couliFont(.footnote, weight: .couliSemibold)
                    .fixedSize(horizontal: false, vertical: true)
                if chosen {
                    CouliIconView(.check, size: CouliComponentMetric.iconSmall, relativeTo: .footnote)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(chosen ? CouliColor.brandEmphasis : CouliColor.textPrimary)
            .padding(.horizontal, CouliSpacing.s2)
            .padding(.vertical, CouliSpacing.s2)
            .background(chosen ? CouliColor.brandSubtle : CouliColor.backgroundSurface, in: Capsule())
            .couliHitTarget()
        }
        .buttonStyle(CouliPlainButtonStyle())
        .disabled(!canSearch)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("search.platform.\(platform)")
    }

    func examples(_ start: SearchStart) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            sectionHeading(start.examplesTitle)
            VStack(spacing: 0) {
                ForEach(start.examples.indices, id: \.self) { index in
                    let example = start.examples[index]
                    Button(action: example.open) {
                        HStack(spacing: CouliSpacing.s2) {
                            CouliIconView(.chat)
                                .foregroundStyle(CouliColor.brandEmphasis)
                                .accessibilityHidden(true)
                            Text(verbatim: example.title)
                                .couliFont(.body)
                                .foregroundStyle(CouliColor.textPrimary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .foregroundStyle(CouliColor.textSecondary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, CouliSpacing.s3)
                        .padding(.vertical, CouliSpacing.s2)
                        .couliHitTarget()
                    }
                    .buttonStyle(CouliPlainButtonStyle())
                    .accessibilityIdentifier("search.agent.example.\(index)")
                }
            }
            .couliCard(padding: 0)
        }
    }

    func sectionHeading(_ title: String) -> some View {
        Text(verbatim: title)
            .couliFont(.body, weight: .couliSemibold)
            .foregroundColor(CouliColor.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

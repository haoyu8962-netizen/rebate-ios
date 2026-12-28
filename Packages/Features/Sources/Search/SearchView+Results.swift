import DesignSystem
import SwiftUI

/// 搜索页内容区：历史、加载、结果（每屏底部常驻口径说明）、空态与推荐、错误、无可搜索平台。
extension SearchView {
    var historyView: some View {
        SearchHistoryView(
            texts: texts, history: history, canSearch: !snapshot.tabs.isEmpty && !snapshot.blocked,
            hotWords: currentWords
        ) { keyword in
            pickKeyword(keyword)
        }
    }

    @ViewBuilder var content: some View {
        switch snapshot.phase {
        case .idle:
            historyView
        case .loading, .content, .empty:
            // 大字时筛选跟随结果滚动。保留同一滚动容器，加载和回包均不重建价格及排序控件。
            if snapshot.phase == .loading, !scrollsFilters {
                ScrollView {
                    VStack(spacing: CouliSpacing.s3) {
                        noticeBanner
                        loadingCards
                    }
                    .padding(CouliSpacing.s4)
                }
                .accessibilityIdentifier("search.loading")
            } else {
                results
            }
        case .error:
            VStack(spacing: 0) {
                noticeBanner.padding(CouliSpacing.s4)
                // DS ErrorState：立即播报并把焦点移到【重试】（共性 16）；限流期间【重试】保持禁用。
                ErrorState(
                    title: SearchErrorText.text(snapshot.error, texts: texts, currentPlatform: snapshot.platform),
                    retryTitle: texts.text(SearchKeys.retry),
                    canAnnounce: canReadFailure,
                    completions: announcements,
                    retryFocusID: "search.error.retry"
                ) {
                    controller.retry()
                }
                .id(snapshot.shownSeq)
                .disabled(snapshot.blocked)
                .accessibilityIdentifier("search.error")
            }
        case .unavailable:
            ScrollView {
                VStack(spacing: CouliSpacing.s4) {
                    if snapshot.notice != nil {
                        noticeBanner
                    } else {
                        Text(verbatim: texts.text(SearchKeys.unavailableTitle))
                            .couliFont(.body)
                            .foregroundColor(CouliColor.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !page.basicMode {
                        page.pasteEntry
                    }
                }
                .frame(maxWidth: SearchLayout.maxContentWidth)
                .padding(CouliSpacing.s4)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("search.unavailable")
            }
        }
    }

    private var results: some View {
        GeometryReader { geometry in
            resultsList(footerHeight: footerHeight(width: geometry.size.width))
                .onAppear {
                    resultsWidth = geometry.size.width
                    resultsHeight = geometry.size.height
                }
                .onChange(of: geometry.size) { size in
                    resultsWidth = size.width
                    resultsHeight = size.height
                }
        }
    }

    /// 每屏底部口径说明区的高度（共性 21）：只由屏宽与字号决定——窄屏（< 375pt）留 4 行、其余 3 行，每行高随字号缩放，
    /// 封顶 SearchLayout.footerMaxHeight；可见卡片变化只换区内文字，放不下时区内滚动，列表可视高度不跳。
    func footerHeight(width: CGFloat) -> CGFloat {
        SearchLayout.footerHeight(width: width, lineHeight: footerLineHeight)
    }

    private func resultsList(footerHeight: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                // 商品行由内层 LazyVGrid 按需加载。外层只排标题、网格和页尾，避免大字号滚动时两层反复估算高度。
                VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 0).id(SearchView.topAnchor)
                        if scrollsFilters {
                            filterRow.dynamicTypeSize(...DynamicTypeSize.accessibility2)
                        }
                        if snapshot.phase != .loading {
                            page.topContent
                        }
                    }
                    noticeBanner
                    resultRows
                }
                .padding(CouliSpacing.s4)
                .frame(maxWidth: SearchLayout.maxContentWidth)
                .frame(maxWidth: .infinity)
                .background(SearchScrollViewLocator(tracker: scrollTracker))
            }
            .coordinateSpace(name: SearchScrollSpace.name)
            .accessibilityIdentifier(snapshot.phase == .loading ? "search.loading" : "search.results")
            .onPreferenceChange(SearchCardFramesKey.self, perform: cardFramesChanged)
            .onAppear { restoreDetailAnchor(proxy) }
            .onChange(of: page.prefersGrid) { _ in
                if let index = page.layoutAnchor?.resolve(snapshot), page.restoreTarget == nil {
                    proxy.scrollTo(index, anchor: .top)
                }
            }
            // 共性 17：只有开始一轮新查询才回到顶部；共性 20、33：滚动恢复任务的接线（可见性、执行器状态变化）。
            .modifier(SearchRestoreHooks(snapshot: snapshot, page: page, tracker: scrollTracker, proxy: proxy) {
                listOnScreen = $0
            })
            // 共性 14：价格口径全文每屏底部常驻（按当前可见卡片选句），不只放在列表最后。
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if hasDisclaimerFooter {
                    disclaimerArea(height: footerHeight)
                }
            }
        }
    }

    private var loadingCards: some View {
        ForEach(0..<3, id: \.self) { _ in
            ProductCardSkeleton(accessibilityLabel: texts.text(SearchKeys.loading))
        }
    }

    @ViewBuilder private var resultRows: some View {
        if snapshot.phase == .loading {
            loadingCards
        } else {
            if snapshot.stale {
                NoticeBar(text: texts.text(SearchKeys.staleNotice), icon: .info)
                    .accessibilityIdentifier("search.staleNotice")
            }
            if snapshot.phase == .empty {
                emptyBlock
            }
            resultCards
            if snapshot.phase == .content || !snapshot.endReached {
                footer
            }
        }
    }

    /// 区高固定（共性 21），放不下就在区内滚动（结果区仍占屏幕大部分；全文在区内可读完）。
    private func disclaimerArea(height: CGFloat) -> some View {
        ScrollView {
            disclaimerFooter
        }
        .frame(height: height)
        .clipped()
        .background(
            CouliColor.backgroundCanvas
                .overlay(alignment: .top) {
                    Rectangle().fill(CouliColor.borderSubtle).frame(height: 1)
                }
                .ignoresSafeArea(edges: .bottom)
        )
        .accessibilityIdentifier("search.disclaimerFooter")
    }

    static let topAnchor = "search.top"

    /// R3-01：卡片框交给跟踪器——有恢复任务时按它校正，否则按实际视口记录顶部结果卡及其偏移（被详情盖住时冻结）。
    private func cardFramesChanged(_ frames: [Int: CGRect]) {
        // LazyVGrid 会提前创建屏外行，两列均按实际视口取说明。推荐卡不参与搜索的持久化锚点。
        scrollTracker.update(frames.filter { $0.key < Self.fallbackIndexBase })
        let inset = hasDisclaimerFooter ? footerHeight(width: resultsWidth) : 0
        let bottom = max(0, resultsHeight - inset)
        let indices = Set(frames.compactMap { $0.value.maxY > 0 && $0.value.minY < bottom ? $0.key : nil })
        if visible != indices {
            visible = indices
        }
    }

    /// 结果里有任何适用说明就常驻说明区（按全部结果判断，滚动时不出现、消失）。
    private var hasDisclaimerFooter: Bool {
        !SearchDisclaimers.footerKeys(snapshot.items + snapshot.fallbackItems).map(texts.text).allSatisfy(\.isEmpty)
    }

    private var disclaimerFooter: some View {
        DisclaimerFooter(lines: screenDisclaimerLines.map { DisclaimerFooter.Line($0) })
            .padding(.horizontal, CouliSpacing.s4)
            .padding(.vertical, CouliSpacing.s2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // 搜索头和底部说明会占用视口。小屏或辅助字号先让出插图区，保留完整条件和清除按钮。
    private var filteredDensity: EmptyStateDensity {
        let inset = hasDisclaimerFooter ? footerHeight(width: resultsWidth) : 0
        // 完整空态至少容纳插图、标题与两行条件、清除按钮，以及组件内外边距。
        let content = CouliPendingTokenMetric.emptyIllustration + CouliComponentMetric.buttonMinHeight
            + 3 * footerLineHeight
        let padding = 2 * (CouliSpacing.s8 + CouliSpacing.s4)
            + 3 * CouliSpacing.s3 + CouliSpacing.s2 + CouliSpacing.s1
        let short = resultsHeight > 0 && resultsHeight - inset < content + padding
        return typeSize.isAccessibilitySize || short ? .compact : .regular
    }

    private var activeFilters: [String] {
        var parts: [String] = []
        if snapshot.hasCoupon {
            parts.append(texts.text(SearchKeys.filterCoupon))
        }
        if snapshot.priceMinFen != nil, snapshot.priceMaxFen != nil {
            parts.append(priceChipTitle)
        } else if snapshot.priceMinFen != nil || snapshot.priceMaxFen != nil {
            parts.append(texts.format(SearchKeys.priceSummary, ["range": priceChipTitle]))
        }
        return parts
    }

    @ViewBuilder private var emptyBlock: some View {
        let filters = activeFilters
        if filters.isEmpty {
            EmptyState(
                title: texts.text(SearchKeys.emptyTitle),
                message: texts.text(SearchKeys.emptyMessage),
                density: scrollsFilters ? .compact : .regular
            )
            .accessibilityIdentifier("search.empty")
        } else {
            let round = snapshot.queryRound
            EmptyState(
                title: texts.text(SearchKeys.emptyFiltered),
                message: texts.format(
                    SearchKeys.currentConditions,
                    ["conditions": CouliFormat.filterConditions(filters)]
                ),
                actionTitle: texts.text(SearchKeys.clearFilters),
                density: filteredDensity
            ) {
                controller.clearFilters(for: round)
            }
            .disabled(snapshot.blocked)
            .accessibilityIdentifier("search.empty")
        }
        if !snapshot.fallbackItems.isEmpty {
            let name = texts.text(SearchErrorText.platformKey(snapshot.platform ?? ""))
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                Text(verbatim: texts.format(SearchKeys.fallbackTitle, ["platform_name": name]))
                    .couliFont(.body, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: texts.format(SearchKeys.fallbackNote, ["platform_name": name]))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: columns, spacing: CouliSpacing.s3) {
                ForEach(Array(snapshot.fallbackItems.enumerated()), id: \.offset) { index, item in
                    card(item, index: SearchView.fallbackIndexBase + index, prefix: "search.fallback")
                        .id(SearchView.fallbackIndexBase + index)
                }
            }
        }
    }

    static let fallbackIndexBase = 10000

    @ViewBuilder private var noticeBanner: some View {
        if let notice = snapshot.notice {
            NoticeBar(
                text: SearchErrorText.text(notice, texts: texts, currentPlatform: snapshot.platform),
                icon: .alert
            )
            .accessibilityIdentifier("search.notice")
        }
    }

    @ViewBuilder private var footer: some View {
        if snapshot.loadingMore {
            ProductCardSkeleton(accessibilityLabel: texts.text(SearchKeys.loading))
                .accessibilityIdentifier("search.loadingMore")
        } else if let issue = pagingFailure {
            let error = issue.error
            // 共性 9：先显示错误文案（带 trace6），再给【重试】。
            VStack(spacing: CouliSpacing.s2) {
                Text(verbatim: pagingMessage(error))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("search.loadMoreError")
                CouliButton(
                    texts.text(SearchKeys.retry), kind: .secondary, size: .compact, isEnabled: !snapshot.blocked
                ) {
                    guard canReadPaging, issue == pagingFailure else { return }
                    pendingAnnouncement = nil
                    controller.retry()
                }
                .accessibilityFocused($loadMoreRetryFocused)
                .accessibilityIdentifier("search.loadMoreRetry")
            }
            .frame(maxWidth: .infinity)
        } else if snapshot.endReached {
            Text(verbatim: texts.text(SearchKeys.end))
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
                .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
                .accessibilityIdentifier("search.end")
        } else {
            CouliButton(texts.text(SearchKeys.loadMore), kind: .text, size: .compact, isEnabled: !snapshot.blocked) {
                controller.loadMore()
            }
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("search.loadMore")
        }
    }

    /// 每屏底部的口径说明：当前可见卡片的 disclaimer_keys（还没有可见记录时用全部结果）。
    private var screenDisclaimerLines: [String] {
        let all = snapshot.items + snapshot.fallbackItems
        let shown = visible.sorted().compactMap { index -> [String: Any]? in
            if index >= SearchView.fallbackIndexBase {
                let fallback = index - SearchView.fallbackIndexBase
                return fallback < snapshot.fallbackItems.count ? snapshot.fallbackItems[fallback] : nil
            }
            return index < snapshot.items.count ? snapshot.items[index] : nil
        }
        return SearchDisclaimers.footerKeys(shown.isEmpty ? all : shown).map(texts.text).filter { !$0.isEmpty }
    }

    func card(_ item: [String: Any], index: Int, prefix: String) -> some View {
        let platform = item["platform"] as? String ?? ""
        let mapping = cardMapping(item, platform: platform)
        let key = item["product_key"] as? String ?? ""
        let ref = item["item_ref"] as? String
        let open = {
            guard !key.isEmpty else { return }
            page.detailAnchor = SearchResultAnchor(snapshot: snapshot, index: index)
            config.onOpenProduct(platform, key, ref)
        }
        let style = SearchCardPresentation(mapping.data, item: item, grid: showsGrid, texts: texts.text)
        return ProductCard(
            mapping.data,
            onBuy: {
                // 列表上的购买直接走 open 流程（APP-06b）。点击前按此刻的配置再核对一次平台购买状态（R2-01）。
                if page.buyAllowed(platform: platform) {
                    config.onBuy(item)
                }
            },
            onDisclaimer: {
                disclaimerIndex = index
                pendingAnnouncement = nil
                disclaimer = DisclaimerNote(lines: mapping.disclaimerLines)
            },
            disclaimerFocus: disclaimerIndex == index ? $infoFocused : nil,
            // 整卡读屏一项、按钮角色、双击进详情（FU-IOS-A11Y-04）
            onOpen: open,
            spokenLabel: style.summary,
            opensContent: true,
            search: style,
            // 契约 image（共性 22）：加载中、为空、失败时显示占位底。
            image: { ProductImage(url: ProductImageSource.url(item["image"])) }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(prefix).\(index)")
        // 两列及推荐卡都上报真实视口坐标。
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: SearchCardFramesKey.self,
                    value: [index: proxy.frame(in: .named(SearchScrollSpace.name))]
                )
            }
        )
    }
}

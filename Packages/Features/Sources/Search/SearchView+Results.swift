import DesignSystem
import SwiftUI

/// 搜索页内容区：历史、加载、结果（每屏底部常驻口径说明）、空态与推荐、错误、无可搜索平台。
extension SearchView {
    @ViewBuilder var content: some View {
        switch snapshot.phase {
        case .idle:
            SearchHistoryView(
                texts: texts, history: history, canSearch: !snapshot.tabs.isEmpty && !snapshot.blocked,
                hotWords: currentWords
            ) { keyword in
                pickKeyword(keyword)
            }
        case .loading:
            ScrollView {
                VStack(spacing: CouliSpacing.s3) {
                    noticeBanner
                    ForEach(0..<3, id: \.self) { _ in
                        ProductCardSkeleton(accessibilityLabel: texts.text(SearchKeys.loading))
                    }
                }
                .padding(CouliSpacing.s4)
            }
            .accessibilityIdentifier("search.loading")
        case .content, .empty:
            results
        case .error:
            VStack(spacing: 0) {
                noticeBanner.padding(CouliSpacing.s4)
                // DS ErrorState：立即播报并把焦点移到【重试】（共性 16）；限流期间【重试】保持禁用。
                ErrorState(
                    title: SearchErrorText.text(snapshot.error, texts: texts, currentPlatform: snapshot.platform),
                    retryTitle: texts.text(SearchKeys.retry)
                ) {
                    controller.retry()
                }
                .disabled(snapshot.blocked)
                .accessibilityIdentifier("search.error")
            }
        case .unavailable:
            VStack(spacing: 0) {
                noticeBanner.padding(CouliSpacing.s4)
                EmptyState(title: texts.text(SearchKeys.unavailableTitle))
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
                        page.topContent
                    }
                    noticeBanner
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
                .padding(CouliSpacing.s4)
                .frame(maxWidth: SearchLayout.maxContentWidth)
                .frame(maxWidth: .infinity)
                .background(SearchScrollViewLocator(tracker: scrollTracker))
            }
            .coordinateSpace(name: SearchScrollSpace.name)
            .accessibilityIdentifier("search.results")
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

    @ViewBuilder private var emptyBlock: some View {
        EmptyState(title: texts.text(SearchKeys.emptyTitle), message: texts.text(SearchKeys.emptyMessage))
            .accessibilityIdentifier("search.empty")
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
            HStack(spacing: CouliSpacing.s2) {
                ProgressView()
                Text(verbatim: texts.text(SearchKeys.loading))
            }
            .couliFont(.footnote)
            .foregroundColor(CouliColor.textSecondary)
            .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("search.loadingMore")
        } else if let error = snapshot.loadMoreError {
            // 共性 9：先显示错误文案（带 trace6），再给【重试】。
            VStack(spacing: CouliSpacing.s2) {
                Text(verbatim: SearchErrorText.text(error, texts: texts, currentPlatform: snapshot.platform))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("search.loadMoreError")
                CouliButton(
                    texts.text(SearchKeys.retry), kind: .secondary, size: .compact, isEnabled: !snapshot.blocked
                ) {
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
        // 下架（30141 / availability=off_shelf，只绑定这张卡）：购买按钮立即置灰（APP-06b 共性第 5、28 条）
        let offShelf = item["availability"] as? String == "off_shelf"
        let mapping = cardMapping(item, platform: platform, offShelf: offShelf)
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
                if page.buyAllowed(platform: platform), !offShelf {
                    config.onBuy(item)
                }
            },
            onDisclaimer: {
                disclaimerIndex = index
                disclaimer = DisclaimerNote(lines: mapping.disclaimerLines)
            },
            disclaimerFocus: disclaimerIndex == index ? $infoFocused : nil,
            // 整卡读屏一项、按钮角色、双击进详情（FU-IOS-A11Y-04）；卡上方的下架胶囊、卡下的比价原因句并进这一项
            onOpen: open,
            spokenLabel: SearchCardSpeech.label(mapping.data, item, texts, offShelf: offShelf, summary: style.summary),
            search: style,
            // 契约 image（共性 22）：加载中、为空、失败时显示占位底。
            image: { ProductRemoteImage(url: ProductImageSource.url(item["image"])) }
        )
        .contentShape(Rectangle())
        // 点卡片进详情（读屏另由整卡一项双击）；卡内 i 按钮与购买按钮各自独立聚焦。
        .onTapGesture(perform: open)
        // 卡下的比价原因行；下架灰胶囊（APP-06v G-D07：下架不出轻提示，卡下可读「商品已下架」，Android b r1 S2-1 同口径）
        .modifier(SearchCardRows(item: item, texts: texts, offShelf: offShelf, onOpen: open) { config.onSimilar(item) })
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

/// 比价无返利原因行（ProductPriceCompareCancelled 的卡片原因行；APP-06b 共性第 15 条：搜索卡关闭比价无返利弹窗后也要渲染原因行与
/// 【看看相似商品】）：卡片上 no_rebate_cause=price_compare 时接在卡片下方。
struct SearchCompareReason: ViewModifier {
    let item: [String: Any]
    let texts: SearchTexts
    let onSimilar: () -> Void

    func body(content: Content) -> some View {
        if item["no_rebate_cause"] as? String == "price_compare" {
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                content
                CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                    Text(verbatim: texts.text(SearchKeys.compareReason))
                        .couliFont(.footnote)
                        .foregroundColor(CouliColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        // 原因句由整卡一项读出（SearchCardSpeech），这里不再单独停留
                        .accessibilityHidden(true)
                    CouliButton(texts.text(SearchKeys.similar), kind: .text, size: .compact, action: onSimilar)
                        .accessibilityIdentifier("search.similar")
                }
                .padding(.horizontal, CouliSpacing.s3)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("search.compareReason")
            }
        } else {
            content
        }
    }
}

/// 卡片下方的附加行：比价无返利原因行、下架状态（APP-06v-b）。
struct SearchCardRows: ViewModifier {
    let item: [String: Any]
    let texts: SearchTexts
    let offShelf: Bool
    let onOpen: () -> Void
    let onSimilar: () -> Void

    func body(content: Content) -> some View {
        content
            .modifier(SearchCompareReason(item: item, texts: texts, onSimilar: onSimilar))
            .modifier(SearchOffShelfState(offShelf: offShelf, label: texts.text("error.30141"), onOpen: onOpen))
    }
}

/// 搜索卡下架状态（APP-06v G-D07）：30141 / open 返回 off_shelf 都由执行器写进这张卡；卡片上方接一行灰胶囊「商品已下架」（读屏可读），
/// 状态变成下架时排队播报一次。按钮仍由映射置灰，不依赖执行器轻提示。
struct SearchOffShelfState: ViewModifier {
    let offShelf: Bool
    let label: String
    /// 点胶囊同点卡片：进详情（胶囊在卡片上方，属于这张卡）。
    let onOpen: () -> Void

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            // 放在卡片上方（同 Android 卡顶状态）：读屏也就排在卡片第一项、购买按钮之前（评审 r1 S2-5）
            if offShelf {
                ProductStatusCapsule(label)
                    .padding(.horizontal, CouliSpacing.s3)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onOpen)
                    // 「商品已下架」由整卡一项最先读出（SearchCardSpeech），胶囊不再单独停留
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("search.offShelf")
            }
            content
        }
        .onChange(of: offShelf) { now in
            guard CouliStatusAnnouncer.shouldAnnounce(was: !now, now: now) else { return }
            CouliStatusAnnouncer.polite(label)
        }
    }
}

/// 搜索结果卡的整卡读屏名（FU-IOS-A11Y-04）：下架胶囊（卡上方）→ 卡片本身（DS `ProductCardSpeech.list`）→ 比价原因句（卡下方），
/// 与眼睛看到的顺序一致；【看看相似商品】仍是独立按钮。
enum SearchCardSpeech {
    static func label(_ data: ProductCardData, _ item: [String: Any], _ texts: SearchTexts, offShelf: Bool,
                      summary: String? = nil) -> String {
        var parts = [summary ?? ProductCardSpeech.list(data)]
        if offShelf {
            parts.insert(texts.text("error.30141"), at: 0)
        }
        if item["no_rebate_cause"] as? String == "price_compare" {
            parts.append(texts.text(SearchKeys.compareReason))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: PriceTerms.spokenPause)
    }
}

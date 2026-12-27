import DesignSystem
import ProductSearch
import SwiftUI
import Trade
import UIKit

/// 搜索页（设计稿 Search、SearchTyping、SearchEmpty、SearchFilterPrice、SearchCardCompare、SearchDisclaimerNote、
/// AdaptNarrowSearch、A11yHitSearch）：返回 + 搜索框（清除）+【搜索】→ 平台 Tab（只显示 search_status=on 的平台）→
/// 排序 → 只看有券 / 价格区间 → 结果列表（比价卡、口径 i 打开说明半屏）→ 翻页；每屏底部常驻口径说明。
/// 状态与请求归属全在 SearchController；页面只发动作、按快照渲染。
public struct SearchView: View {
    let config: SearchPageConfig
    @ObservedObject var controller: SearchController
    @ObservedObject var history: SearchHistory
    @ObservedObject var page: SearchPageConfig
    @State var hotWords: SearchHotWords?
    @State var disclaimer: DisclaimerNote?
    /// 打开过说明半屏的那张卡（关闭后焦点回到它的 i 按钮）。
    @State var disclaimerIndex: Int?
    /// 当前在屏幕上的卡片（每屏底部的口径说明按可见卡片选句，共性 14）。
    @State var visible: Set<Int> = []
    /// 结果列表此刻在屏幕上（没被详情盖住）：恢复滚动位置只在它出现后做（R2-02）。
    @State var listOnScreen = false
    /// 滚动位置的记录与恢复（R3-01）：最近的卡片框、底层 UIScrollView、待校正的恢复目标。
    @State var scrollTracker = SearchScrollTracker()
    @State var resultsWidth: CGFloat = 0
    @State var resultsHeight: CGFloat = 0
    @ScaledMetric(relativeTo: .footnote) var minimumColumnWidth: CGFloat = 156
    /// 每屏底部口径说明区的一行高度（随字号缩放；区高只由屏宽与字号决定，不随内容变，共性 21）。
    @ScaledMetric(relativeTo: .caption) var footerLineHeight: CGFloat = 18
    @AccessibilityFocusState var infoFocused: Bool
    @AccessibilityFocusState var priceChipFocused: Bool
    @AccessibilityFocusState var loadMoreRetryFocused: Bool
    @State var presentingSearch = false
    @State var searchCompletion = 0
    @State var fieldFocused = false
    @State var composition = SearchComposition()
    @Environment(\.dynamicTypeSize) var typeSize
    /// 等播报结束再移焦的那条翻页失败文案。
    @State var pendingAnnouncement: String?

    struct DisclaimerNote: Identifiable {
        let id = UUID()
        let lines: [String]
    }

    public init(config: SearchPageConfig) {
        self.config = config
        controller = config.controller
        history = config.history
        page = config
    }

    var texts: SearchTexts {
        config.texts
    }

    var snapshot: SearchSnapshot {
        controller.snapshot
    }

    public var body: some View {
        searchSurface
            .background(CouliColor.backgroundCanvas.ignoresSafeArea())
            .modifier(searchInput)
            .onAppear(perform: openOnce)
            .task(id: shouldLoadWords) { await refreshWords() }
            .onDisappear { hotWords = nil }
            .onChange(of: snapshot.loadMoreError) { error in
                if let error {
                    announceLoadMoreFailure(error)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.announcementDidFinishNotification)) {
                focusRetryIfPending($0.userInfo?[UIAccessibility.announcementStringValueUserInfoKey] as? String ?? "")
            }
            .sheet(item: $disclaimer, onDismiss: { infoFocused = true }, content: disclaimerSheet)
            .sheet(isPresented: pricePresented, onDismiss: { priceChipFocused = true }, content: { priceSheet })
    }

    /// 结果页改词时把输入页盖在结果上，不把列表移出视图树，也不改变筛选和翻页状态。
    @ViewBuilder private var searchSurface: some View {
        if snapshot.phase == .idle {
            inputPage
        } else {
            let editing = fieldFocused && !snapshot.tabs.isEmpty && snapshot.phase != .unavailable
            resultPage(editing: editing)
                .accessibilityElement(children: editing ? .ignore : .contain)
                .opacity(editing ? 0 : 1)
                .accessibilityHidden(editing)
                .allowsHitTesting(!editing)
                .overlay {
                    if editing {
                        inputPage
                    }
                }
        }
    }

    private var inputPage: some View {
        VStack(spacing: 0) {
            if !page.input.isEmpty || (snapshot.phase == .idle && !page.basicMode && page.fieldPaste != nil) {
                inputActions
            }
            if snapshot.phase == .idle {
                pasteSlots
            }
            searchableContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func resultPage(editing: Bool) -> some View {
        VStack(spacing: 0) {
            // 保留页头占位，原生分段和开关在输入页出现时不能留在可访问树里。
            if editing {
                header.hidden()
            } else {
                header
            }
            if let stop = page.stopped {
                ProductStopBanner(message: texts.text(stop.reason.messageKey), button: texts.text(stop.searchKey),
                                  close: texts.text(SearchKeys.sheetClose)) {
                    page.stopped = nil
                    page.onSimilar(stop.searchProduct)
                } dismiss: {
                    page.stopped = nil
                }
                .onAppear { CouliStatusAnnouncer.polite(texts.text(stop.reason.messageKey)) }
            }
            pasteSlots
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            purchaseTimeout
        }
    }

    /// 结果跟发起页走。三家都关闭时，查返利入口跟着说明在内容区显示。
    @ViewBuilder private var pasteSlots: some View {
        if page.pasteResult != nil || page.pendingTrack != nil || page.recognizing {
            VStack(spacing: CouliSpacing.s3) {
                if snapshot.phase != .unavailable {
                    page.pendingTrack
                }
                page.pasteResult
                if page.recognizing {
                    ProgressView {
                        Text(verbatim: texts.text("state.loading"))
                    }
                    .accessibilityIdentifier("search.recognizing")
                }
            }
            .padding(.horizontal, CouliSpacing.s4)
            .padding(.top, CouliSpacing.s3)
            .frame(maxWidth: SearchLayout.maxContentWidth)
            .frame(maxWidth: .infinity)
        }
    }

    /// 列表卡购买 8 秒没有响应（ProductBuyTimeout；APP-06b 共性第 29 条）：页底「网络不稳定，请重试」+【重试】（同键重放原请求）。
    @ViewBuilder private var purchaseTimeout: some View {
        if let purchase = page.purchaseController, purchase.state.phase == .timeout {
            // 渲染时捕获这次超时的编号（r3g NEW-02），旧回调重放不了之后的超时
            let ticket = purchase.state.loadingTicket
            RetryBanner(
                message: texts.text(SearchKeys.buyTimeout),
                retryTitle: texts.text(SearchKeys.retry),
                isEnabled: !purchase.state.rateLimited
            ) {
                purchase.retryAfterTimeout(ticket)
            }
            .padding(.horizontal, CouliSpacing.s4)
            .padding(.vertical, CouliSpacing.s2)
            .accessibilityIdentifier("search.buyTimeout")
        }
    }

    /// 下滑、点关闭、读屏返回都丢弃价格草稿。后台回收时尚未关闭的面板随页面恢复。
    private var pricePresented: Binding<Bool> {
        Binding(get: { page.showsPriceSheet }, set: { presented in
            if !presented {
                page.closePriceSheet()
            }
        })
    }

    private var priceSheet: some View {
        SearchPriceSheet(
            texts: texts,
            minText: Binding(get: { page.priceDraftMin ?? "" }, set: { page.priceDraftMin = $0 }),
            maxText: Binding(get: { page.priceDraftMax ?? "" }, set: { page.priceDraftMax = $0 }),
            presets: page.pricePresets,
            canApply: !snapshot.blocked,
            onClose: page.closePriceSheet,
            onApply: { min, max in
                let applied = controller.setFilters(hasCoupon: snapshot.hasCoupon, minFen: min, maxFen: max)
                if applied {
                    page.closePriceSheet()
                }
                return applied
            }
        )
    }

    func openPriceSheet() {
        // 从当前生效的价格开始；面板打开期间的页面重建保留草稿。
        if page.priceDraftMin == nil, page.priceDraftMax == nil {
            page.priceDraftMin = snapshot.priceMinFen.map(SearchPriceInput.yuanText) ?? ""
            page.priceDraftMax = snapshot.priceMaxFen.map(SearchPriceInput.yuanText) ?? ""
        }
        page.showsPriceSheet = true
    }

    /// 第一次出现：有保存的页面状态就恢复（共性 20），否则按路由参数打开；没有关键词的新页面把焦点放到输入框。
    private func openOnce() {
        history.onOpen?()
        if page.start(), !snapshot.tabs.isEmpty {
            presentingSearch = true
            fieldFocused = true
        }
    }

    func submit() {
        guard !snapshot.blocked, !page.recognizing, !snapshot.tabs.isEmpty, !composition.isComposing else { return }
        guard page.allowsKeyword(page.input) else {
            fieldFocused = false
            if page.basicMode {
                page.requestFullFunction()
            } else {
                page.submitExternal(page.input)
            }
            return
        }
        if let target = currentWords?.shortcut(for: page.input), page.openShortcut(target) {
            fieldFocused = false
            return
        }
        searchProducts()
    }

    /// 热词、历史和联想条目都只搜索商品。关键词直达只在用户明确提交输入框时生效。
    func pickKeyword(_ keyword: String) {
        page.input = keyword
        searchProducts()
    }

    private func searchProducts() {
        guard !page.recognizing, page.allowsKeyword(page.input), controller.submit(page.input) else { return }
        page.isPastedDraft = false
        page.input = controller.snapshot.keyword
        history.record(page.input)
        fieldFocused = false
        // 不能把系统搜索会话留在详情页下面，否则从详情返回 Tab 根时仍会停在商品页。
        searchCompletion += 1
    }

    /// 翻页失败（共性 16，与 DS ErrorState 同一顺序）：立即播报错误文案（默认播报，打断当前朗读），播报结束后焦点移到
    /// 【重试】；结束通知没来时兜底 8 秒移焦；读屏没开时直接移焦。
    private func announceLoadMoreFailure(_ error: SearchResultView) {
        let text = SearchErrorText.text(error, texts: texts, currentPlatform: snapshot.platform)
        guard UIAccessibility.isVoiceOverRunning else {
            loadMoreRetryFocused = true
            return
        }
        pendingAnnouncement = text
        UIAccessibility.post(notification: .announcement, argument: text)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            focusRetryIfPending(text)
        }
    }

    func focusRetryIfPending(_ text: String?) {
        guard let pending = pendingAnnouncement, text == nil || text == pending else { return }
        pendingAnnouncement = nil
        loadMoreRetryFocused = true
    }
}

extension SearchView {
    /// 卡片自己的口径，不受滚动时整屏页脚的有券、无券选择影响。动作固定在滚动正文下方。
    private func disclaimerSheet(_ note: DisclaimerNote) -> some View {
        CouliFormSheet(
            title: texts.text(SearchKeys.disclaimerTitle),
            closeLabel: texts.text(SearchKeys.sheetClose),
            closeID: "search.disclaimer.close",
            onClose: closeDisclaimer
        ) {
            Text(verbatim: note.lines.joined(separator: "\n"))
                .couliFont(.body)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("search.disclaimer.body")
        } actions: {
            CouliButton(
                texts.text(SearchKeys.disclaimerClose),
                kind: .secondary,
                fillsWidth: true,
                action: closeDisclaimer
            )
            .accessibilityIdentifier("search.disclaimer.ok")
            .padding(CouliSpacing.s4)
        }
    }

    private func closeDisclaimer() {
        disclaimer = nil
    }
}

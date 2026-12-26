import Clipboard
import DesignSystem
import SwiftUI

/// 首页互动卡与搜索页使用同一个入口。打开时不读剪贴板。
struct RebateLookupEntry: View {
    @ObservedObject var clipboard: AppClipboard

    var body: some View {
        CouliButton(ClipboardDraftTexts.text("lookup.entry"), kind: .text, size: .compact,
                    isEnabled: clipboard.pasteEnabled, horizontalPadding: 0, action: clipboard.beginLookup)
            .accessibilityIdentifier("lookup.open")
    }
}

struct RebateLookupView: View {
    @ObservedObject var clipboard: AppClipboard
    @ObservedObject var draft: RebateLookup
    var share: AppShare?
    @FocusState private var editing: Bool

    private var submitTitle: String {
        if draft.retryable {
            return ClipboardDraftTexts.text("clipboard.retry")
        }
        return ClipboardDraftTexts.text(draft.rows.isEmpty ? "lookup.title" : "lookup.again")
    }

    /// 交付稿 rebateCheck：查出结果后【重新查询】降为次按钮（网络失败的【重试】仍是主按钮）。
    private var resubmitIsSecondary: Bool {
        !draft.retryable && !draft.rows.isEmpty
    }

    /// 只查出一件可买商品时，底栏主按钮是【查看商品与购买方式】（稿 checkQuote4）；多件时各卡自己进详情。
    private var singleQuoteIndex: Int? {
        guard draft.rows.count == 1, clipboard.availableCard(draft.rows[0]) != nil else { return nil }
        return 0
    }

    var body: some View {
        if let share, draft.selectingShare {
            shareSelection(share)
        } else {
            sheet
        }
    }

    private var sheet: some View {
        ScrollViewReader { proxy in
            CouliSheet(
                title: ClipboardDraftTexts.text("lookup.title"),
                closeLabel: ClipboardDraftTexts.text("clipboard.card_list.close"),
                closeID: "lookup.close",
                onClose: { clipboard.closeLookup(draft) },
                content: {
                    Text(verbatim: ClipboardDraftTexts.text("lookup.heading"))
                        .couliFont(.body, weight: .couliSemibold)
                        .foregroundColor(CouliColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    editor
                    if let notice = draft.notice {
                        Text(verbatim: notice)
                            .couliFont(.footnote)
                            .foregroundColor(CouliColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("lookup.notice")
                    }
                    if draft.searchByName {
                        searchAlternative
                    }
                    if !draft.rows.isEmpty {
                        Text(verbatim: ClipboardDraftTexts.format(
                            "lookup.results",
                            ["count": String(draft.rows.count)]
                        ))
                        .couliFont(.body, weight: .couliSemibold)
                        .foregroundColor(CouliColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                        .id("lookup.results")
                    }
                    ForEach(Array(draft.rows.enumerated()), id: \.offset) { index, row in
                        result(row, index: index, revision: draft.revision)
                            .id(index)
                    }
                    if draft.rows.isEmpty, !draft.searchByName {
                        shortcuts
                    }
                }, actions: {
                    if let index = singleQuoteIndex {
                        let revision = draft.revision
                        CouliButton(ClipboardDraftTexts.text("lookup.view"), isEnabled: clipboard.pasteEnabled,
                                    fillsWidth: true) {
                            clipboard.lookupDetail(draft, index: index, revision: revision)
                        }
                        .accessibilityIdentifier("lookup.view")
                    }
                    CouliButton(submitTitle, kind: resubmitIsSecondary ? .secondary : .primary,
                                isLoading: clipboard.busy,
                                isEnabled: clipboard.pasteEnabled && !draft.input
                                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                fillsWidth: true) {
                        editing = false
                        clipboard.queryLookup(draft)
                    }
                    .accessibilityIdentifier("lookup.submit")
                }
            )
            .onAppear {
                if let index = draft.selectedRow {
                    proxy.scrollTo(index, anchor: .center)
                }
            }
            .onChange(of: draft.rows.count) { count in
                if count > 0 {
                    proxy.scrollTo("lookup.results", anchor: .top)
                }
            }
        }
    }

    private func shareSelection(_ share: AppShare) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            Text(verbatim: share.texts.text("hub.source"))
                .couliFont(.body, weight: .couliSemibold)
                .accessibilityAddTraits(.isHeader)
            editor
            CouliButton(share.texts.text(draft.rows.isEmpty ? "hub.parse" : "hub.retry"),
                        isLoading: clipboard.busy,
                        isEnabled: clipboard.pasteEnabled && !draft.input
                            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        fillsWidth: true) {
                editing = false
                clipboard.queryLookup(draft)
            }
            .accessibilityIdentifier("hub.parse")
            if let notice = draft.notice {
                Text(verbatim: notice).couliFont(.footnote).foregroundColor(CouliColor.textSecondary)
            }
            if draft.searchByName {
                searchAlternative
            }
            let revision = draft.revision
            ForEach(Array(draft.rows.enumerated()), id: \.offset) { index, row in
                result(row, index: index, revision: revision)
                if let card = clipboard.availableCard(row), share.shareable(card) {
                    CouliButton(share.texts.text("hub.pick"), size: .compact, isEnabled: clipboard.pasteEnabled,
                                fillsWidth: true) {
                        guard clipboard.lookup === draft, !draft.returningFromDetail, revision == draft.revision,
                              clipboard.currentOrigin() == draft.origin, clipboard.pasteEnabled,
                              let card = clipboard.availableCard(row), share.shareable(card),
                              let origin = UUID(uuidString: draft.origin) else { return }
                        draft.selectedRow = index
                        draft.returningFromDetail = true
                        if !share.open(from: card, origin: origin) {
                            draft.returningFromDetail = false
                        }
                    }
                    .accessibilityIdentifier("hub.pick.\(index)")
                } else if clipboard.availableCard(row) != nil {
                    Text(verbatim: share.texts.text("hub.unavailable"))
                        .couliFont(.footnote).foregroundColor(CouliColor.textSecondary)
                }
            }
        }
        .couliCard(padding: CouliSpacing.s4)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            let hint = share?.texts.text("hub.paste_hint") ?? ClipboardDraftTexts.text("lookup.hint")
            TextField(text: Binding(get: { draft.input }, set: draft.edit), axis: .vertical) {
                Text(verbatim: hint)
            }
            .lineLimit(2...5)
            .focused($editing)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .couliFont(.body)
            .foregroundColor(CouliColor.textPrimary)
            .padding(CouliSpacing.s3)
            .background(CouliColor.backgroundMuted, in: RoundedRectangle(cornerRadius: CouliRadius.small))
            .disabled(clipboard.busy)
            .accessibilityLabel(Text(verbatim: hint))
            .accessibilityIdentifier("lookup.input")
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s3, verticalSpacing: CouliSpacing.s1) {
                SystemPasteControl(style: .tinted, isEnabled: clipboard.pasteEnabled, identifier: "lookup.paste") {
                    clipboard.beginPaste(entry: AppClipboard.isHomeOrigin(draft.origin)
                        ? ManualPasteAction.entryHome : ManualPasteAction.entrySearchTyping)
                }
                if !draft.input.isEmpty {
                    CouliButton(ClipboardDraftTexts.text("lookup.clear"), kind: .text, size: .compact,
                                isEnabled: !clipboard.busy) {
                        draft.edit("")
                        editing = true
                    }
                    .accessibilityIdentifier("lookup.clear")
                    .couliFlowPushTrailing()
                }
            }
        }
    }

    /// 稿 rebateCheck 的次要入口：按商品名搜索、优惠券与预估返利说明（帮助中心）。有结果或已提示改搜时不重复出现。
    private var shortcuts: some View {
        VStack(spacing: 0) {
            shortcut("lookup.by_name", identifier: "lookup.byName") { clipboard.lookupSearch(draft) }
            Rectangle().fill(CouliColor.borderSubtle).frame(height: 1).accessibilityHidden(true)
            shortcut("lookup.help", identifier: "lookup.help") { clipboard.lookupHelp(draft) }
        }
        .padding(.horizontal, CouliSpacing.s4)
        .background(CouliColor.backgroundCanvas, in: RoundedRectangle(cornerRadius: CouliRadius.card))
    }

    private func shortcut(_ key: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: CouliSpacing.s2) {
                Text(verbatim: ClipboardDraftTexts.text(key))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                CouliIconView(.chevron, size: CouliComponentMetric.iconSmall)
                    .foregroundColor(CouliColor.textSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
            .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle())
        .disabled(!clipboard.pasteEnabled)
        .accessibilityIdentifier(identifier)
    }

    private var searchAlternative: some View {
        CouliButton(ClipboardDraftTexts.text("clipboard.search_by_name"), kind: .text, size: .compact,
                    isEnabled: clipboard.pasteEnabled) {
            clipboard.lookupSearch(draft)
        }
        .accessibilityIdentifier("lookup.searchByName")
    }

    @ViewBuilder
    private func result(_ row: ParseRow, index: Int, revision: Int) -> some View {
        if let issue = clipboard.productIssue(row) {
            ClipboardProductIssueView(issue: issue, multiple: draft.rows.count > 1, index: index,
                                      enabled: clipboard.pasteEnabled) {
                clipboard.lookupSimilar(draft, index: index, revision: revision)
            }
        } else if let card = clipboard.availableCard(row) {
            let data = clipboard.cardMapping(card).data
            let style = SearchCardPresentation(data, item: card, grid: false, texts: AppSearchTexts().text)
            let open = { clipboard.lookupDetail(draft, index: index, revision: revision) }
            // ProductCard 约定点卡手势由调用方挂（读屏整卡一项在卡内）；外面再包 Button 会让卡内的购买 / 说明按钮嵌进按钮里，
            // 读屏整卡项变成空名按钮。整卡按压态要在 DesignSystem 的 ProductCard 里统一加，不在这里单独改。
            ProductCard(data, onBuy: open, onOpen: open, search: style) {
                ProductImage(url: ProductImageSource.url(card["image"]))
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .disabled(!clipboard.pasteEnabled)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lookup.result.\(index)")
        } else {
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                if let source = row.sourceCaption {
                    Text(verbatim: source).lineLimit(1).truncationMode(.middle)
                }
                Text(verbatim: AppClipboard.rowText(row, traceId: draft.trace))
                    .fixedSize(horizontal: false, vertical: true)
                if row.errorCode == ParseResultAction.unrecognized {
                    CouliButton(ClipboardDraftTexts.text("clipboard.search_by_name"), kind: .text, size: .compact,
                                isEnabled: clipboard.pasteEnabled) {
                        clipboard.lookupSearch(draft, row: index, revision: revision)
                    }
                }
            }
            .couliFont(.footnote)
            .foregroundColor(CouliColor.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .couliCard(padding: CouliSpacing.s3)
            .accessibilityIdentifier("lookup.error.\(index)")
        }
    }
}

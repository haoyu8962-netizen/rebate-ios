import Clipboard
import DesignSystem
import SwiftUI

struct RebateLookupView: View {
    @ObservedObject var clipboard: AppClipboard
    @ObservedObject var draft: RebateLookup
    var share: AppShare?
    var revealEditor: (() -> Void)?
    @StateObject private var editorFocus = LookupEditorFocus()
    static let editorID = "lookup.editor"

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
        guard draft.rows.count == 1, draft.localIssues.isEmpty, let card = draft.rows[0].card,
              clipboard.lookupProblem(card) == nil else { return nil }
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
                    correctionPrompts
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
                    if draft.rows.isEmpty, !draft.searchByName || !draft.allowsNameSearch() {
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
                        editorFocus.dismiss()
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
            .onChange(of: editorFocus.request) { _ in
                proxy.scrollTo(Self.editorID, anchor: .top)
            }
            .onChange(of: draft.rows.count) { count in
                if count > 0, draft.localIssues.isEmpty {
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
                editorFocus.dismiss()
                clipboard.queryLookup(draft)
            }
            .accessibilityIdentifier("hub.parse")
            if let notice = draft.notice {
                Text(verbatim: notice).couliFont(.footnote).foregroundColor(CouliColor.textSecondary)
            }
            correctionPrompts
            let revision = draft.revision
            ForEach(Array(draft.rows.enumerated()), id: \.offset) { index, row in
                result(row, index: index, revision: revision)
                if let card = row.card, clipboard.lookupProblem(card) == nil, share.shareable(card) {
                    CouliButton(share.texts.text("hub.pick"), size: .compact, isEnabled: clipboard.pasteEnabled,
                                fillsWidth: true) {
                        guard clipboard.lookup === draft, !draft.returningFromDetail, revision == draft.revision,
                              clipboard.currentOrigin() == draft.origin, clipboard.pasteEnabled, share.shareable(card),
                              clipboard.lookupProblem(card) == nil,
                              let origin = UUID(uuidString: draft.origin) else { return }
                        draft.selectedRow = index
                        draft.returningFromDetail = true
                        if !share.open(from: card, origin: origin) {
                            draft.returningFromDetail = false
                        }
                    }
                    .accessibilityIdentifier("hub.pick.\(index)")
                } else if row.card != nil {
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
            LookupTextEditor(draft: draft, focus: editorFocus, hint: hint, isEnabled: !clipboard.busy)
                .overlay(alignment: .topLeading) {
                    if draft.input.isEmpty {
                        Text(verbatim: hint)
                            .couliFont(.body)
                            .foregroundColor(CouliColor.textSecondary)
                            .lineLimit(2)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .padding(CouliSpacing.s3)
                .background(CouliColor.backgroundMuted, in: RoundedRectangle(cornerRadius: CouliRadius.small))
                .id(Self.editorID)
                .onChange(of: editorFocus.request) { _ in revealEditor?() }
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s3, verticalSpacing: CouliSpacing.s1) {
                SystemPasteControl(style: .tinted, isEnabled: clipboard.pasteEnabled, identifier: "lookup.paste") {
                    clipboard.beginPaste(entry: AppClipboard.isHomeOrigin(draft.origin)
                        ? ManualPasteAction.entryHome : ManualPasteAction.entrySearchTyping)
                }
                if !draft.input.isEmpty {
                    CouliButton(ClipboardDraftTexts.text("lookup.clear"), kind: .text, size: .compact,
                                isEnabled: !clipboard.busy) {
                        draft.edit("")
                        editorFocus.focus()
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
            if draft.allowsNameSearch() {
                shortcut("lookup.by_name", identifier: "lookup.byName") { clipboard.lookupSearch(draft) }
                Rectangle().fill(CouliColor.borderSubtle).frame(height: 1).accessibilityHidden(true)
            }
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
}

extension RebateLookupView {
    @ViewBuilder private var correctionPrompts: some View {
        if let issue = draft.singleIssue {
            correctionActions(issue)
        }
        ForEach(draft.localIssues, id: \.id) { issue in
            if let source = issue.source {
                let code = source.rejection == nil ? ParseResultAction.unrecognized : ParseResultAction
                    .unsupported
                let reason = ClipboardDraftTexts.text(ParseResultAction.key(code))
                VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                    Text(verbatim: ClipboardDraftTexts.format("lookup.item_error", [
                        "number": String(source.number), "reason": reason,
                    ]))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    correctionActions(issue)
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private func correctionActions(_ issue: LookupIssue, canSearch: Bool = true) -> some View {
        let modify = ClipboardDraftTexts.text("lookup.modify")
        let search = LookupCorrection(title: issue.cardTitle, platform: issue.platform, fromCard: true).actionTitle
        let number = issue.source.map { String($0.number) }
        return CouliFlowLayout(horizontalSpacing: CouliSpacing.s3, verticalSpacing: CouliSpacing.s1) {
            CouliButton(modify, kind: .text, size: .compact, isEnabled: !clipboard.busy) {
                guard clipboard.lookup === draft, clipboard.currentOrigin() == draft.origin,
                      draft.revision == issue.revision, !draft.returningFromDetail, !clipboard.busy else { return }
                editorFocus.focus(issue.source)
            }
            .accessibilityIdentifier("lookup.modify.\(issue.id)")
            .accessibilityLabel(Text(verbatim: number.map {
                ClipboardDraftTexts.format("lookup.modify_item", ["number": $0])
            } ?? modify))
            if canSearch, draft.allowsNameSearch() {
                CouliButton(search, kind: .text, size: .compact, isEnabled: clipboard.pasteEnabled) {
                    clipboard.lookupSearch(draft, issue: issue)
                }
                .accessibilityIdentifier("lookup.byName.\(issue.id)")
                .accessibilityLabel(Text(verbatim: number.map {
                    ClipboardText.productName(issue.cardTitle) == nil
                        ? ClipboardDraftTexts.format("lookup.search_item", ["number": $0])
                        : ClipboardDraftTexts.format("lookup.similar_item", ["number": $0, "action": search])
                } ?? search))
            }
        }
    }

    @ViewBuilder
    private func result(_ row: ParseRow, index: Int, revision: Int) -> some View {
        let problem = row.card.flatMap(clipboard.lookupProblem)
        if let card = row.card, problem == nil {
            let data = clipboard.cardMapping(card).data
            let style = SearchCardPresentation(data, item: card, grid: false, texts: AppSearchTexts().text)
            let open = { clipboard.lookupDetail(draft, index: index, revision: revision) }
            // ProductCard 约定点卡手势由调用方挂（读屏整卡一项在卡内）；外面再包 Button 会让卡内的购买 / 说明按钮嵌进按钮里，
            // 读屏整卡项变成空名按钮。整卡按压态要在 DesignSystem 的 ProductCard 里统一加，不在这里单独改。
            ProductCard(data, onBuy: open, onOpen: open, search: style) {
                ProductRemoteImage(url: ProductImageSource.url(card["image"]))
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .disabled(!clipboard.pasteEnabled)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lookup.result.\(index)")
        } else {
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                if let raw = row.hitRaw {
                    Text(verbatim: raw).lineLimit(1).truncationMode(.middle)
                }
                Text(verbatim: problem?.message ?? AppClipboard.rowText(row, traceId: draft.trace))
                    .fixedSize(horizontal: false, vertical: true)
                if problem != nil || AppClipboard.searchableError(row.errorCode) {
                    correctionActions(draft.issue(for: row, id: String(index)),
                                      canSearch: problem?.canSearch ?? true)
                }
            }
            .couliFont(.footnote)
            .foregroundColor(CouliColor.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .couliCard(padding: CouliSpacing.s3)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lookup.error.\(index)")
        }
    }
}

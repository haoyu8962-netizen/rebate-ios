import Clipboard
import Combine
import DesignSystem
import Foundation
import Router
import Search
import SwiftUI

extension AppClipboard {
    static let searchLookup = "product_lookup"

    /// 空输入框只填入，再由用户确认。无可搜平台或有回落提示时，原「粘贴查返利」入口仍可直接使用。
    func installSearchPaste(_ page: SearchPageConfig, id: UUID) {
        page.containsLink = Self.isLookupText
        page.isQuotedPaste = { ClipboardText.quotedTitle($0) != nil }
        page.captureLink = { [weak self, weak page] in
            guard let self, let page, searchIsCurrent(id) else { return nil }
            return searchDraft(pasteTicket(entry: ManualPasteAction.entrySearchTyping), page: page)
        }
        page.fieldPaste = AnyView(SearchFieldPaste(clipboard: self) { [weak self, weak page] in
            guard let self, let page else { return nil }
            return beginSearchPaste(page, id: id)
        })
        page.pasteEntry = AnyView(SearchPasteEntry(clipboard: self) { [weak self, weak page] in
            guard let self, let page else { return nil }
            return beginSearchLookup(page, id: id)
        })
        page.pasteResult = AnyView(SearchPasteResult(clipboard: self, origin: id.uuidString))
        if let key = searchExclusions.removeValue(forKey: id) {
            page.initialExcludedProductKey = key
        }
        bindSearchCorrection(id) { [weak page] query, platform, productKey in
            page?.searchByName(query, platform: platform, excludingProductKey: productKey)
        }
        page.onKeywordSubmitted = { [weak self] in
            // 只清本页已完成的反馈。旧按钮再回调时，原结果编号不再有效。
            guard let self, searchIsCurrent(id), result?.origin == id.uuidString else { return }
            result = nil
        }
        // cancelTasks 在切页、场景、身份和隐私失效时都会同步发布 busy。两次点击之间丢弃已经失效的原文。
        page.pasteObservation = $busy.combineLatest($blocked).sink { [weak self, weak page] busy, blocked in
            MainActor.assumeIsolated {
                guard let self, let page else { return }
                page.discardStalePaste()
                page.allowsPaste = self.deps.privacy() == .consented
                page.pasteBusy = busy
                page.pasteBlocked = blocked
            }
        }
    }

    /// 形似链接或口令的输入只交给手动查询，不作为普通搜索词或历史。
    static func isLookupText(_ text: String) -> Bool {
        ClipboardText.containsReference(text)
    }

    func beginSearchPaste(_ page: SearchPageConfig, id: UUID) -> PasteDelivery? {
        guard searchIsCurrent(id), page.input.isEmpty, page.controller.snapshot.phase == .idle else { return nil }
        let revision = page.inputRevision
        return beginPaste(entry: ManualPasteAction.entrySearchTyping) { [weak self, weak page] ticket, text in
            guard let self, let page, searchIsCurrent(id) else { return }
            page.fillPaste(text, revision: revision, draft: searchDraft(ticket, page: page))
        }
    }

    /// 全关或回落提示上的入口走商品查询半屏。延迟交付时若平台已经恢复或查询已切换，丢弃本次粘贴。
    func beginSearchLookup(_ page: SearchPageConfig, id: UUID) -> PasteDelivery? {
        let snapshot = page.controller.snapshot
        guard searchIsCurrent(id), snapshot.phase == .unavailable || snapshot.notice != nil else { return nil }
        let round = snapshot.queryRound
        return beginPaste(entry: Self.searchLookup) { [weak self, weak page] ticket, text in
            guard let self, let page, searchIsCurrent(id) else { return }
            let current = page.controller.snapshot
            guard current.queryRound == round, current.phase == .unavailable || current.notice != nil else { return }
            _ = showSearchLookup(text, origin: ticket.origin, page: page)
        }
    }

    private func showSearchLookup(_ text: String, origin: String, page: SearchPageConfig) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        beginLookup()
        guard let lookup, lookup.origin == origin else { return false }
        lookup.allowsNameSearch = { [weak page] in page?.controller.snapshot.tabs.isEmpty == false }
        lookup.edit(text)
        queryLookup(lookup)
        return true
    }

    private func searchIsCurrent(_ id: UUID) -> Bool {
        watcher.inForeground && path.last?.route == Self.searchRoute && path.last?.id == id
            && lookup == nil && deps.privacy() == .consented && overlayClear()
    }

    private func searchDraft(_ ticket: PasteTicket, page: SearchPageConfig) -> SearchPasteDraft {
        SearchPasteDraft(isCurrent: { [weak self] in
            guard let self else { return false }
            return watcher.inForeground && ownsPaste(ticket) && lookup == nil
        }, submit: { [weak self, weak page] text in
            guard let self, let page, watcher.inForeground, ownsPaste(ticket), lookup == nil, pasteEnabled,
                  !blockActive else { return false }
            let links = ClipboardClassifier.productLinks(text, shareDomains: shareDomains())
            if links.count > 1 {
                // 多条走查返利半屏，保留原文、每条纠错和超限提示，不擅自截断。
                return showSearchLookup(text, origin: ticket.origin, page: page)
            }
            handlePaste(entry: ticket.entry, text: text, origin: ticket.origin)
            return true
        })
    }
}

private struct SearchFieldPaste: View {
    @ObservedObject var clipboard: AppClipboard
    let begin: @MainActor () -> PasteDelivery?

    var body: some View {
        SystemPasteControl(
            style: .plain, isEnabled: clipboard.pasteEnabled, identifier: "clipboard.searchPaste",
            accessibilityHint: ClipboardDraftTexts.text("lookup.heading"), onBegin: begin
        )
        .fixedSize()
    }
}

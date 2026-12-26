import Clipboard
import Combine
import DesignSystem
import Foundation
import Search
import SwiftUI

/// BR-ID-16：搜索框内粘贴只填字。三家都没开搜索时的独立按钮才直接查返利。
extension AppClipboard {
    static let searchDisabledLookup = "search_disabled_lookup"

    func connectSearch(_ page: SearchPageConfig, id: UUID) {
        let origin = id.uuidString
        page.fieldPaste = AnyView(SearchFieldPaste(clipboard: self) { [weak self, weak page] in
            guard let self, let page, page.input.isEmpty, page.controller.snapshot.phase == .idle else { return nil }
            let revision = page.fieldRevision
            return beginSearchPaste(origin: origin) { [weak page] text in
                page?.acceptPaste(text, revision: revision)
            }
        })
        page.pasteEntry = AnyView(SearchDisabledPaste(clipboard: self, origin: origin))
        page.pasteResult = AnyView(SearchPasteResult(clipboard: self, origin: origin))
        bindSearchFill(id) { [weak page] query in page?.searchByName(query) }
        page.submitExternal = { [weak self, weak page] text in
            guard let page, page.input == text, !page.controller.snapshot.tabs.isEmpty else { return }
            self?.submitSearchText(text, origin: origin, source: .searchField)
        }
        page.onInputEdited = { [weak self] in
            guard let self, result?.origin == origin else { return }
            result = nil
        }
        // 读取系统粘贴内容期间仍可手动打字，解析期间锁住输入框。任务结束或被取消时一并解锁。
        page.observeParsing($busy.map { [weak self] busy in
            guard let self else { return false }
            return busy && reading == nil && currentOrigin() == origin
        }.eraseToAnyPublisher())
    }

    func beginSearchPaste(origin: String, fill: @escaping PasteDelivery) -> PasteDelivery? {
        guard ownsSearch(origin), pasteEnabled, !blockActive else { return nil }
        return startRead(entry: ManualPasteAction.entrySearchTyping, fill: fill)
    }

    private func ownsSearch(_ origin: String) -> Bool {
        path.last?.route == Self.searchRoute && currentOrigin() == origin && lookup == nil
            && watcher.inForeground && deps.privacy() == .consented && overlayClear()
    }

    func submitSearchText(_ text: String, origin: String, source: ParseSource) {
        guard ownsSearch(origin), !busy else { return }
        guard !blockActive else {
            notice(origin: origin, key: ParseResultAction.key(ParseResultAction.rateLimited), traceId: nil)
            return
        }
        result = nil
        let rules = rules()
        let domains = shareDomains()
        if source == .disabledSearch, ClipboardText.length(text) <= rules.maxLength,
           ClipboardClassifier.inviteTriggered(text, shareDomains: domains, rules: rules) {
            let decision = ManualPasteAction.decide(entry: ManualPasteAction.entrySearchTyping, text: text,
                                                    rules: rules, shareDomains: domains)
            if decision.actionRaw == ManualPasteAction.invite, let code = decision.code {
                offerInvite(code, text: text, origin: origin, autoTask: false)
                return
            }
        }
        let input = SearchInput.resolve(text, rules: rules, shareDomains: domains)
        switch input {
        case let .product(upload, title):
            manualParse(upload, title: title, origin: origin, source: source)
        case .unsupported:
            let key = ParseResultAction.key(ParseResultAction.unsupported)
            if source == .disabledSearch {
                notice(origin: origin, key: key, traceId: nil)
            } else {
                searchFailure(origin, key: key, text: text)
            }
        case .tooLong:
            show(origin, .notice(ClipboardDraftTexts.format("lookup.length", ["count": String(rules.maxLength)])))
        case .tooMany:
            show(origin, .notice(ClipboardDraftTexts.format("lookup.limit", ["count": String(rules.maxUploadLinks)])))
        case .keyword, .unrecognized:
            searchFailure(origin, key: ParseResultAction.key(ParseResultAction.unrecognized), text: text)
        }
    }

    private func searchFailure(_ origin: String, key: String, text: String) {
        show(origin, .unrecognized(ClipboardDraftTexts.text(key), prefill: ClipboardText.productTitleHint(text)))
    }

    func completeManualParse(_ action: ParseAction, origin: String, retry: ParseRetry) {
        if retry.source == .searchField, action.errorCode == ParseResultAction.unsupported {
            let message = ClipboardDraftTexts.text(ParseResultAction.key(ParseResultAction.unsupported))
            show(origin, .unrecognized(message, prefill: retry.title ?? action.searchHint))
            return
        }
        act(
            action,
            origin: origin,
            retry: retry,
            preferSheet: retry.source == .disabledSearch || retry.source == .automatic
        )
    }
}

private struct SearchFieldPaste: View {
    @ObservedObject var clipboard: AppClipboard
    let begin: @MainActor () -> PasteDelivery?

    var body: some View {
        SystemPasteControl(style: .plain, isEnabled: clipboard.pasteEnabled, identifier: "clipboard.searchPaste",
                           onBegin: begin)
            .fixedSize()
    }
}

private struct SearchDisabledPaste: View {
    @ObservedObject var clipboard: AppClipboard
    let origin: String

    var body: some View {
        VStack(spacing: CouliSpacing.s2) {
            Text(verbatim: ClipboardDraftTexts.text("clipboard.search_disabled"))
                .couliFont(.body)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("clipboard.searchPaste.hint")
            SystemPasteControl(style: .tinted, isEnabled: clipboard.pasteEnabled,
                               identifier: "clipboard.searchLookup",
                               accessibilityHint: ClipboardDraftTexts.text("clipboard.search_disabled")) {
                guard clipboard.currentOrigin() == origin else { return nil }
                return clipboard.beginPaste(entry: AppClipboard.searchDisabledLookup)
            }
        }
    }
}

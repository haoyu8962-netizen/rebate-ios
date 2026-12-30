import Foundation
import ProductSearch

/// 文字由输入框保管，票据只保管发起页与会话。App 在提交的时刻再次核对，不把剪贴板依赖引入 Search。
@MainActor
public struct SearchPasteDraft {
    let isCurrent: @MainActor () -> Bool
    let submit: @MainActor (String) -> Bool

    public init(isCurrent: @escaping @MainActor () -> Bool, submit: @escaping @MainActor (String) -> Bool) {
        self.isCurrent = isCurrent
        self.submit = submit
    }
}

public extension SearchPageConfig {
    internal var isPrivateInput: Bool {
        stagedPaste != nil || containsLink(input)
    }

    /// 普通关键词也要核对粘贴票据，用户点搜索前不存原文。只有链接、口令等内容交给识别器。
    private var requiresLookup: Bool {
        // 来自粘贴控件的摘录、分享句和多行文本只能本机识别，不能拿整段当用户输入的关键词。
        containsLink(input) || (stagedPaste != nil && (input.contains(where: \.isNewline)
                || isQuotedPaste(input)))
    }

    internal var canSubmit: Bool {
        let snapshot = controller.snapshot
        guard !departed, snapshot.phase != .unavailable, !pasteBusy,
              !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if isPrivateInput {
            guard allowsPaste, !pasteBlocked, stagedPaste?.isCurrent() == true else { return false }
            if requiresLookup {
                return true
            }
        }
        return !snapshot.blocked && SearchQuery.normalizeKeyword(input).unicodeScalars.count <= SearchQuery.keywordMax
    }

    internal func inputChanged(from old: String) {
        guard old != input else { return }
        inputRevision += 1
        if input.isEmpty {
            stagedPaste = nil
        } else if stagedPaste == nil, containsLink(input) {
            // 长按、外接键盘和系统粘贴控件都能填入链接，不能把其中任何一条当普通关键词发送。
            stagedPaste = captureLink()
        }
    }

    func fillPaste(_ text: String, revision: Int, draft: SearchPasteDraft) {
        guard !departed, inputRevision == revision, input.isEmpty, controller.snapshot.phase == .idle,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, draft.isCurrent() else { return }
        stagedPaste = draft
        input = text
    }

    func discardStalePaste() {
        if isPrivateInput, stagedPaste?.isCurrent() != true {
            cancelEditing()
        }
    }

    func cancelEditing() {
        inputRevision += 1
        correctionPlatform = nil
        correctionProductKey = nil
        stagedPaste = nil
        input = controller.snapshot.keyword
    }

    /// 主动确认才交给识别器。普通关键词才走商品搜索、进入搜索历史。
    @discardableResult
    func submitInput() -> Bool {
        if let stagedPaste, !stagedPaste.isCurrent() {
            cancelEditing()
            return false
        }
        guard canSubmit else { return false }
        if requiresLookup {
            guard let stagedPaste, stagedPaste.submit(input) else { return false }
            cancelEditing()
            return true
        }
        let previous = controller.snapshot.queryRound
        guard controller.submit(input, platform: correctionPlatform, resettingFilters: true,
                                excludingProductKey: correctionProductKey) else { return false }
        onKeywordSubmitted()
        correctionPlatform = nil
        correctionProductKey = nil
        stagedPaste = nil
        if previous != controller.snapshot.queryRound {
            clearPriceDraft()
        }
        input = controller.snapshot.keyword
        history.record(input)
        return true
    }

    internal func switchPlatform(to platform: String) {
        if controller.selectTab(platform, resettingFilters: true) {
            correctionPlatform = nil
            correctionProductKey = nil
            clearPriceDraft()
        }
    }

    internal func clearAppliedFilters() {
        let snapshot = controller.snapshot
        guard snapshot.phase == .empty, snapshot.hasCoupon || snapshot.priceMinFen != nil || snapshot.priceMaxFen != nil
        else { return }
        if controller.setFilters(hasCoupon: false, minFen: nil, maxFen: nil) {
            clearPriceDraft()
        }
    }

    private func clearPriceDraft() {
        priceDraftMin = nil
        priceDraftMax = nil
        showsPriceSheet = false
    }

    /// 搜索发现只接收关键词。服务端下发的链接、口令不能借点击热词触发主动识别。
    internal func keywordSuggestions(_ words: [String]) -> [String] {
        words.filter { !containsLink($0) }
    }

    /// 识别失败后的商品名可用来搜索。没有可用标题时回到输入框，不以原链接搜索或记入历史。
    func searchByName(_ query: String, platform: String? = nil, excludingProductKey: String? = nil) {
        guard !departed, controller.snapshot.phase != .unavailable else { return }
        cancelEditing()
        correctionPlatform = platform
        input = containsLink(query) ? "" : query
        correctionProductKey = excludingProductKey
        if input.isEmpty || !submitInput() {
            if let platform, !controller.snapshot.tabs.contains(platform) {
                correctionPlatform = nil
            }
            focusInputRequest += 1
        }
    }
}

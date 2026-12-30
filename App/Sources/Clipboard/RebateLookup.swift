import Clipboard
import Combine
import CouliNetwork
import Foundation
import Generated
import Router

/// 仅在查返利半屏存活。原文不写入路由、搜索历史、日志或可恢复状态。
@MainActor
final class RebateLookup: ObservableObject {
    /// 从搜索页进入的半屏随搜索开关联动，停搜时不再引导用户按商品名搜索。
    var allowsNameSearch: @MainActor () -> Bool = { true }
    var selectingShare = false
    var origin: String
    var returningFromDetail = false
    var selectedRow: Int?
    @Published private(set) var input = ""
    @Published var rows: [ParseRow] = []
    @Published private(set) var sources = LookupSources()
    var failedHit: ParseRow?
    private(set) var canUseTitles = false
    @Published var notice: String?
    @Published var retryable = false
    @Published var searchByName = false
    var trace: String?
    private(set) var revision = 0

    init(origin: String) {
        self.origin = origin
    }

    func edit(_ value: String) {
        guard !input.utf16.elementsEqual(value.utf16) else { return }
        input = value
        clearQuote()
    }

    func clearQuote() {
        revision += 1
        let edited = !rows.isEmpty || !sources.local.isEmpty
        rows = []
        sources = LookupSources()
        failedHit = nil
        canUseTitles = false
        trace = nil
        retryable = false
        searchByName = false
        selectedRow = nil
        notice = edited ? ClipboardDraftTexts.text("lookup.edited") : nil
    }

    /// 只上传原分类器允许的链接和标题。重复链接按首次出现顺序合并，超限提示编辑，不拆请求。
    func prepare(rules: ClipboardRules, domains: [String], admission: LookupAdmission = LookupAdmission()) -> String? {
        clearQuote()
        notice = nil
        guard ClipboardText.length(input) <= rules.maxLength else {
            notice = ClipboardDraftTexts.format("lookup.length", ["count": String(rules.maxLength)])
            return nil
        }
        let candidates = ClipboardClassifier.productLinks(input, shareDomains: domains)
        var disabled: [String: LookupRejection] = [:]
        for value in Set(candidates) {
            disabled[value] = admission.rejection(value)
        }
        let links = candidates.filter { disabled[$0] == nil }
        sources = LookupSources(input, accepted: candidates, domains: domains, disabled: disabled)
        guard ClipboardClassifier.productRejection(input, links: links, rules: rules) == nil else {
            let code = disabled.isEmpty ? ParseResultAction.unrecognized : ParseResultAction.unsupported
            notice = ClipboardDraftTexts.text(ParseResultAction.key(code))
            searchByName = true
            return nil
        }
        var seen: Set<String> = []
        let unique = links.filter { seen.insert($0).inserted }
        guard unique.count <= rules.maxUploadLinks else {
            notice = ClipboardDraftTexts.format("lookup.limit", ["count": String(rules.maxUploadLinks)])
            return nil
        }
        if unique.count < links.count {
            notice = ClipboardDraftTexts.format("lookup.duplicates", ["count": String(links.count - unique.count)])
        }
        canUseTitles = true
        return ClipboardText.manualUpload(unique, input: input, limit: rules.maxUploadLinks)
    }
}

extension AppClipboard {
    func beginShareSelection(_ origin: String) {
        guard lookup == nil, path.last?.route == AppShare.hub, currentOrigin() == origin, pasteEnabled else { return }
        let draft = RebateLookup(origin: origin)
        draft.selectingShare = true
        lookup = draft
    }

    func beginLookup() {
        guard pasteEnabled, !blockActive, lookup == nil,
              homeRoot() || path.last?.route == Self.searchRoute else { return }
        prompt = nil
        result = nil
        lookup = RebateLookup(origin: currentOrigin())
    }

    func closeLookup(_ draft: RebateLookup) {
        guard lookup === draft else { return }
        lookup = nil
        manualGen += 1
        publishOwner()
        cancelTasks()
    }

    /// 只保留从本半屏主动打开的详情及原页面，其它页面切换直接丢弃。
    func updateLookupOrigin() {
        guard let draft = lookup, draft.origin != currentOrigin() || draft.returningFromDetail else { return }
        guard draft.returningFromDetail else { lookup = nil; return }
        if draft.selectingShare, path.contains(where: { $0.id.uuidString == draft.origin }),
           path.last?.route == AppShare.route || path.last?.route == AppShare.authManageRoute {
            return
        }
        if path.last?.route == Self.productDetailRoute || path.last?.route == Self.loginRoute {
            return
        }
        guard currentOrigin() == draft.origin || (Self.isHomeOrigin(draft.origin) && homeRoot()) else {
            lookup = nil
            return
        }
        draft.origin = currentOrigin()
        draft.returningFromDetail = false
        objectWillChange.send()
    }

    func queryLookup(_ draft: RebateLookup) {
        guard lookup === draft, draft.origin == currentOrigin(), pasteEnabled, !blockActive,
              let upload = draft.prepare(
                  rules: rules(),
                  domains: shareDomains(),
                  admission: LookupAdmission(config: config)
              ) else { return }
        let revision = draft.revision
        let title = ClipboardText.singleCandidateName(draft.input)
        manualParse(upload, title: title, origin: draft.origin) { [weak self, weak draft] action in
            guard let self, let draft, lookup === draft, draft.revision == revision else { return }
            receiveLookup(action, draft: draft)
        }
    }

    private func receiveLookup(_ action: ParseAction, draft: RebateLookup) {
        draft.trace = action.traceId
        switch action.actionRaw {
        case ParseResultAction.openDetail:
            if let card = action.card {
                draft.rows = [action.rows.first ?? ParseRow(card: card, errorCode: nil, hitRaw: nil)]
            }
        case ParseResultAction.cardList:
            if action.inline, action.errorCode == ParseResultAction.forceUpdateCode {
                enterForceUpdate(action)
                return
            }
            if action.rows.contains(where: { $0.card == nil && $0.errorCode == ParseResultAction.rateLimited }) {
                block(ErrorActionMapper.defaultRetryAfterMillis)
            }
            draft.rows = action.rows
        case ParseResultAction.forceUpdate:
            enterForceUpdate(action)
        default:
            if action.actionRaw == ParseResultAction.retryAfter {
                block(action.disableMs ?? ErrorActionMapper.defaultRetryAfterMillis)
            }
            draft.failedHit = action.failedHit
            draft.searchByName = action.actionRaw == ParseResultAction.searchPrefill
                || Self.searchableError(action.errorCode)
            draft.retryable = action.retryable
            draft.notice = ClipboardDraftTexts.error(
                action.textKey,
                traceId: action.showTrace6 == true ? action.traceId : nil
            )
        }
    }

    func lookupDetail(_ draft: RebateLookup, index: Int, revision: Int) {
        guard lookup === draft, !draft.returningFromDetail, draft.origin == currentOrigin(), draft.revision == revision,
              draft.rows.indices.contains(index), let card = draft.rows[index].card,
              pasteEnabled, !blockActive, lookupProblem(card) == nil else { return }
        draft.selectedRow = index
        draft.returningFromDetail = true
        if !openDetail(card) {
            draft.returningFromDetail = false
            draft.notice = ClipboardDraftTexts.text(ParseResultAction.key(ParseResultAction.unrecognized))
        }
    }

    func lookupSearch(_ draft: RebateLookup, issue: LookupIssue? = nil) {
        guard lookup === draft, draft.origin == currentOrigin(), !draft.returningFromDetail,
              draft.allowsNameSearch(), pasteEnabled, !blockActive,
              issue == nil || issue?.revision == draft.revision else { return }
        let source = issue == nil ? draft.sources.source(for: nil, in: draft.input) : issue?.source
        var title: String?
        if draft.canUseTitles {
            title = ClipboardText.productName(issue?.cardTitle)
            if title == nil, let source, draft.sources.links.contains(source) {
                title = source.title(in: draft.input)
            }
        }
        let correction = LookupCorrection(title: title, platform: issue?.platform,
                                          fromCard: issue?.productKey != nil, productKey: issue?.productKey)
        closeLookup(draft)
        applyCorrection(correction, origin: draft.origin)
    }

    /// 先收起半屏再打开帮助中心，与改搜同一顺序。
    func lookupHelp(_ draft: RebateLookup) {
        guard lookup === draft, draft.origin == currentOrigin(), pasteEnabled, !blockActive else { return }
        closeLookup(draft)
        open(Self.helpRoute, [:])
    }
}

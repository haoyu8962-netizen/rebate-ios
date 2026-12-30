import Clipboard
import Combine
import CouliNetwork
import Foundation

/// 仅在查返利半屏存活。原文不写入路由、搜索历史、日志或可恢复状态。
@MainActor
final class RebateLookup: ObservableObject, Identifiable {
    var selectingShare = false
    var origin: String
    var returningFromDetail = false
    var selectedRow: Int?
    @Published private(set) var input = ""
    @Published var rows: [ParseRow] = []
    @Published var notice: String?
    @Published var retryable = false
    @Published var searchByName = false
    var trace: String?
    private(set) var revision = 0

    init(origin: String) {
        self.origin = origin
    }

    func edit(_ value: String) {
        guard input != value else { return }
        input = value
        clearQuote()
    }

    func clearQuote() {
        revision += 1
        let edited = !rows.isEmpty
        rows = []
        trace = nil
        retryable = false
        searchByName = false
        selectedRow = nil
        notice = edited ? ClipboardDraftTexts.text("lookup.edited") : nil
    }

    /// 只上传原分类器允许的链接和标题。重复链接按首次出现顺序合并，超限提示编辑，不拆请求。
    func prepare(rules: ClipboardRules, domains: [String]) -> String? {
        clearQuote()
        notice = nil
        guard ClipboardText.length(input) <= rules.maxLength else {
            notice = ClipboardDraftTexts.format("lookup.length", ["count": String(rules.maxLength)])
            return nil
        }
        let links = ClipboardClassifier.productLinks(input, shareDomains: domains, rules: rules)
        guard ClipboardClassifier.productRejection(input, links: links, rules: rules) == nil else {
            notice = ClipboardDraftTexts.text(ParseResultAction.key(ParseResultAction.unrecognized))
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
        return ClipboardText.uploadText(links: unique, text: input, maxLinks: rules.maxUploadLinks)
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
        cancelAutomatic()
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
        guard lookup === draft, draft.origin == currentOrigin(), pasteEnabled, !blockActive else { return }
        let policy = rules()
        let domains = shareDomains()
        if !draft.selectingShare, ClipboardText.length(draft.input) <= policy.maxLength,
           ClipboardClassifier.inviteTriggered(draft.input, shareDomains: domains, rules: policy) {
            let decision = ManualPasteAction.decide(entry: ManualPasteAction.entryHome, text: draft.input,
                                                    rules: policy, shareDomains: domains)
            if decision.actionRaw == ManualPasteAction.invite, let code = decision.code {
                closeLookup(draft)
                offerInvite(code, text: draft.input, origin: draft.origin, autoTask: false)
                return
            }
        }
        guard let upload = draft.prepare(rules: policy, domains: domains) else { return }
        let revision = draft.revision
        let title = ClipboardText.productTitleHint(draft.input)
        manualParse(upload, title: title, origin: draft.origin) { [weak self, weak draft] action in
            guard let self, let draft, lookup === draft, draft.revision == revision else { return }
            receiveLookup(action, draft: draft)
        }
    }

    private func receiveLookup(_ action: ParseAction, draft: RebateLookup) {
        draft.trace = action.traceId
        if let row = resultRow(action, title: ClipboardText.productTitleHint(draft.input)) {
            draft.rows = [row]
            return
        }
        switch action.actionRaw {
        case ParseResultAction.cardList:
            if action.inline, action.errorCode == ParseResultAction.forceUpdateCode {
                enterForceUpdate(action)
                return
            }
            if action.rows.contains(where: { $0.card == nil && $0.errorCode == ParseResultAction.rateLimited }) {
                block(ErrorActionMapper.defaultRetryAfterMillis)
            }
            draft.rows = receiveProducts(action.rows)
        case ParseResultAction.forceUpdate:
            enterForceUpdate(action)
        default:
            if action.actionRaw == ParseResultAction.retryAfter {
                block(action.disableMs ?? ErrorActionMapper.defaultRetryAfterMillis)
            }
            draft.searchByName = action.actionRaw == ParseResultAction.searchPrefill
            draft.retryable = action.retryable
            draft.notice = ClipboardDraftTexts.error(
                action.textKey,
                traceId: action.showTrace6 == true ? action.traceId : nil
            )
        }
    }

    func lookupDetail(_ draft: RebateLookup, index: Int, revision: Int) {
        guard lookup === draft, !draft.returningFromDetail, draft.origin == currentOrigin(), draft.revision == revision,
              draft.rows.indices.contains(index), let card = availableCard(draft.rows[index]),
              pasteEnabled, !blockActive else { return }
        draft.selectedRow = index
        draft.returningFromDetail = true
        if !openDetail(card) {
            draft.returningFromDetail = false
            draft.notice = ClipboardDraftTexts.text(ParseResultAction.key(ParseResultAction.unrecognized))
        }
    }

    func lookupSearch(_ draft: RebateLookup, row: Int? = nil, revision: Int? = nil) {
        guard lookup === draft, draft.origin == currentOrigin(), !draft.returningFromDetail,
              pasteEnabled, !blockActive else { return }
        let title: String?
        if let row {
            guard draft.revision == revision, draft.rows.indices.contains(row),
                  draft.rows[row].errorCode == ParseResultAction.unrecognized else { return }
            title = draft.rows[row].searchHint
        } else {
            title = ClipboardText.productTitleHint(draft.input)
        }
        closeLookup(draft)
        if let top = path.last, let fill = fills[top.id] {
            fill(String((title ?? "").prefix(Self.searchQueryMax)))
        } else {
            open(Self.searchRoute, title.map { ["q": .string($0)] } ?? [:])
        }
    }

    /// 先收起半屏再打开帮助中心，与改搜同一顺序。
    func lookupHelp(_ draft: RebateLookup) {
        guard lookup === draft, draft.origin == currentOrigin(), pasteEnabled, !blockActive else { return }
        closeLookup(draft)
        open(Self.helpRoute, [:])
    }
}

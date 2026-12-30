import Combine
import CouliNetwork
import Foundation

/// 每个详情页独立持有。身份与展示许可由 App 注入；草稿、原始请求和幂等键只在本次半屏内存活。
@MainActor
public final class ProductFeedbackController: ObservableObject {
    public enum State: Equatable, Sendable {
        case idle
        case editing
        case submitting
        case failed(SearchResultView)
        case sent
    }

    public static let noteLimit = 100
    @Published public private(set) var state: State = .idle
    @Published public private(set) var reason: ProductFeedbackReason?
    @Published public private(set) var note = ""
    @Published public private(set) var noteWasLimited = false
    public let platform: String
    private let productKey: String
    private let api: SearchApi
    private let expected: RequestOwnership
    private let access: @MainActor () -> Bool
    private let block: RetryBlock
    private var quote: ProductFeedbackQuote?
    private var original: ApiCall?
    private var owner: RequestOwner?
    private var task: Task<Void, Never>?
    private var left = false

    public init(
        api: SearchApi, platform: String, productKey: String, expected: RequestOwnership,
        clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        canSubmit: @escaping @MainActor () -> Bool
    ) {
        self.api = api
        self.platform = platform
        self.productKey = productKey
        self.expected = expected
        access = canSubmit
        block = RetryBlock(clock: clock)
    }

    deinit {
        owner?.invalidate()
        task?.cancel()
    }

    public var noteCount: Int {
        note.unicodeScalars.count
    }

    public var retryBlocked: Bool {
        !left && block.active
    }

    public var isPresented: Bool {
        state != .idle && state != .sent
    }

    private var available: Bool {
        !left && access()
    }

    private var editable: Bool {
        isPresented && state != .submitting
    }

    public var canSubmit: Bool {
        available && editable && quote != nil && reason != nil && !retryBlocked
    }

    public func canOpen(_ product: [String: Any]) -> Bool {
        available && ProductFeedbackQuote(product, platform: platform, productKey: productKey, showsRebate: false) !=
            nil
    }

    public func open(_ product: [String: Any], showsRebate: Bool = true) {
        guard checkAccess(), !isPresented,
              let quote = ProductFeedbackQuote(product, platform: platform,
                                               productKey: productKey, showsRebate: showsRebate) else { return }
        self.quote = quote
        // 半屏关闭时原始内容与报错编号已丢弃。限流还没到期则说明新表单为何暂不可提交。
        state = retryBlocked
            ? .failed(SearchResultView(stateRaw: SearchStateRaw.error, textKey: "error.42901", code: 42901))
            : .editing
    }

    public func select(_ reason: ProductFeedbackReason) {
        guard checkAccess(), editable, self.reason != reason else { return }
        self.reason = reason
        edited()
    }

    public func setNote(_ text: String) {
        guard checkAccess(), editable else { return }
        // JSON Schema maxLength 计 Unicode 码点。若上限落在一个组合字符中间，连同它的修饰符一起舍去。
        var count = 0
        let prefix = text.prefix { character in
            count += character.unicodeScalars.count
            return count <= Self.noteLimit
        }
        noteWasLimited = prefix.endIndex != text.endIndex
        // Swift 字符串等值不保证请求字节一致。只要实际发出的说明有变化，下一次就必须使用新键。
        let changed = !note.utf8.elementsEqual(prefix.utf8)
        note = String(prefix)
        if changed {
            edited()
        }
    }

    private func edited() {
        original = nil
        if !retryBlocked {
            state = .editing
        }
    }

    public func submit() {
        guard checkAccess(), canSubmit, let quote, let reason else { return }
        guard let call = original ?? quote.call(reason: reason, note: note) else {
            state = .failed(Self.invalidReply())
            return
        }
        original = call
        state = .submitting
        let request = RequestOwner()
        owner = request
        task = Task { @MainActor [weak self, api, expected] in
            guard request.isValid, self?.checkAccess() == true else { return }
            let result = await api.send(call, isValid: { request.isValid }, expected: expected)
            guard let self, request.isValid, owner === request, checkAccess() else { return }
            owner = nil
            task = nil
            settle(result)
        }
    }

    /// 取消同一轮所有后续写出与迟到响应。关闭、重开或改字不能跳过服务端的 Retry-After。
    public func close() {
        owner?.invalidate()
        owner = nil
        task?.cancel()
        task = nil
        clearDraft()
        state = .idle
    }

    public func leave() {
        guard !left else { return }
        left = true
        block.cancelTimer()
        close()
    }

    @discardableResult
    public func checkAccess() -> Bool {
        guard available else {
            // 同一归属下功能开关可能临时关闭。清空当次输入与在途请求，恢复后只能重新填写。
            // 真正出栈或网络层已确认归属失效时由 leave() 永久作废。
            if state != .idle {
                close()
            }
            return false
        }
        return true
    }

    private func clearDraft() {
        quote = nil
        original = nil
        reason = nil
        note = ""
        noteWasLimited = false
    }

    private func settle(_ result: ApiResult) {
        switch result {
        case let .success(data, traceID, _):
            guard let id = JSON.string(JSON.parse(data)?["feedback_id"]),
                  (1...64).contains(id.unicodeScalars.count),
                  id.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else {
                state = .failed(Self.invalidReply(traceID))
                return
            }
            clearDraft()
            state = .sent
        case .sessionCleared:
            leave()
        case let .localReject(reason) where Self.revoked.contains(reason):
            leave()
        default:
            failure(result)
        }
    }

    private func failure(_ result: ApiResult) {
        let wait = SearchResults.disableMillis(result)
        if wait > 0 {
            block.start(wait) { [weak self] in self?.objectWillChange.send() }
        }
        // 幂等冲突本身即要求重新提交。没有附带页面动作时也不能沿用产生冲突的键。
        if case let .failure(code, _, _, _, effect, _) = result, code == 20901 || effect.replay == .newKey {
            original = nil
        }
        switch result {
        case let .transportFailure(kind, _, _, _) where kind == "timeout" || kind == "disconnect":
            let key = kind == "timeout" ? "state.timeout" : "net.unavailable"
            state = .failed(SearchResultView(stateRaw: SearchStateRaw.error, textKey: key, code: -1))
        case let .failure(30144, _, _, traceID, _, _):
            // 反馈失败没有触发转链或购买，不能提示正在自动重新获取购买链接。
            state = .failed(SearchResultView(stateRaw: SearchStateRaw.error, textKey: "feedback.quote_expired",
                                             code: 30144, traceId: traceID ?? ""))
        default:
            state = .failed(SearchResults.envelope(result).map(SearchResultState.map)
                ?? SearchResults.transportError(result))
        }
    }

    private static func invalidReply(_ traceID: String? = nil) -> SearchResultView {
        SearchResultView(stateRaw: SearchStateRaw.error, textKey: SearchErrorText.genericKey,
                         code: -1, traceId: traceID ?? "")
    }

    private static let revoked: Set<String> = [
        LocalRejectReason.accountMismatch, LocalRejectReason.basicModeDenied, LocalRejectReason.callCancelled,
        LocalRejectReason.sessionChanged, LocalRejectReason.sessionCleared,
    ]
}

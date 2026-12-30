import Combine
import CouliNetwork
import Foundation

/// 备注只随本次半屏存在。改动请求才换幂等键，离页、撤回同意或身份变化作废整次填写。
@MainActor
public final class ProductFeedbackController: ObservableObject {
    public enum Phase: Equatable {
        case editing
        case sending
        case refreshing
        case refreshFailed
        case unavailable
    }

    public static let noteLimit = 100
    @Published public private(set) var presented = false
    @Published public private(set) var reason: ProductFeedbackReason?
    @Published public private(set) var note = ""
    @Published public private(set) var phase = Phase.editing
    @Published public private(set) var error: SearchResultView?
    @Published public private(set) var retryBlocked = false
    @Published public private(set) var replacement: ProductFeedbackQuote?
    @Published public private(set) var enabled = false

    public var onSent: @MainActor () -> Void = {}
    public var applyRefresh: @MainActor ([String: Any], ProductFeedbackQuote) -> Void = { _, _ in }
    private let api: SearchApi
    private let currentQuote: @MainActor () -> ProductFeedbackQuote?
    private let currentOwner: @MainActor () -> RequestOwnership?
    private let requests = InFlightRequests()
    private var owner: RequestOwnership?
    private var quote: ProductFeedbackQuote?
    private var pending: (body: String, key: String)?
    private var observation: SearchObservation?
    private let block: RetryBlock
    private var seq: Int64 = 0
    private var left = false

    public init(
        api: SearchApi, config: SearchConfigSource? = nil,
        currentOwner: @escaping @MainActor () -> RequestOwnership?,
        currentQuote: @escaping @MainActor () -> ProductFeedbackQuote?,
        clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.api = api
        self.currentOwner = currentOwner
        self.currentQuote = currentQuote
        block = RetryBlock(clock: clock)
        enabled = currentOwner() != nil
        observation = config?.observeSearchConfig { [weak self] in self?.recheck() }
    }

    public var visible: Bool {
        enabled && !left && currentOwner() != nil && currentQuote() != nil
    }

    public var canSubmit: Bool {
        presented && reason != nil && phase == .editing && !retryBlocked
    }

    public func recheck() {
        let active = currentOwner()
        enabled = !left && active != nil
        if presented, active != owner || !enabled {
            dismiss()
        }
    }

    public func open() {
        guard !presented, !left, let active = currentOwner(), let current = currentQuote() else { return }
        owner = active
        quote = current
        presented = true
    }

    public func select(_ value: ProductFeedbackReason) {
        guard presented, phase == .editing else { return }
        reason = value
    }

    public func edit(_ value: String) {
        guard presented, phase == .editing else { return }
        // JSON Schema maxLength 按 Unicode 码点；截断时不切开一个可见字符。
        var count = 0
        note = String(value.prefix { character in
            count += character.unicodeScalars.count
            return count <= Self.noteLimit
        })
    }

    public func dismiss() {
        seq += 1
        requests.cancelAll()
        presented = false
        reason = nil
        note = ""
        quote = nil
        owner = nil
        pending = nil
        replacement = nil
        phase = .editing
        error = nil
    }

    public func leave() {
        left = true
        dismiss()
        observation?.cancel()
        observation = nil
        block.cancelTimer()
    }

    public func submit() {
        recheck()
        guard canSubmit, !block.active, let reason, let quote, let owner else { return }
        guard let now = currentQuote(), quote.platform == now.platform, quote.productKey == now.productKey else {
            dismiss()
            return
        }
        guard now == quote else {
            showReplacement(now)
            return
        }
        guard let body = quote.body(reason: reason, note: note) else { return }
        let key = pending.flatMap { $0.body == body ? $0.key : nil } ?? UUID().uuidString.lowercased()
        pending = (body, key)
        phase = .sending
        error = nil
        let call = ApiCall(operationId: "submitProductFeedback", pathParams: ["product_key": quote.productKey],
                           body: body, idempotencyKey: key)
        send(call, owner) { [weak self] result in self?.submitted(result) }
    }

    private func send(_ call: ApiCall, _ fixed: RequestOwnership, settle: @escaping @MainActor (ApiResult) -> Void) {
        seq += 1
        let ticket = seq
        requests.send(api, call, seq: ticket, expected: fixed) { [weak self] result in
            guard let self, !left, presented, seq == ticket else { return }
            guard fixed == currentOwner() else {
                dismiss()
                return
            }
            settle(result)
        }
    }

    private func submitted(_ result: ApiResult) {
        if case let .success(data, _, _) = result, let id = JSON.parse(data)?["feedback_id"] as? String,
           (1...64).contains(id.unicodeScalars.count) {
            dismiss()
            onSent()
            return
        }
        fail(result)
        phase = .editing
        if case let .failure(code, _, _, _, _, _) = result {
            switch code {
            case 30144:
                pending = nil
                refresh()
            case 30145, 10405:
                phase = .unavailable
            case 20001, 42901:
                pending = nil
            default:
                break
            }
        }
    }

    private func fail(_ result: ApiResult) {
        error = SearchResults.envelope(result).map(SearchResultState.map) ?? SearchResults.transportError(result)
        let delay = SearchResults.disableMillis(result)
        guard delay > 0 else { return }
        retryBlocked = true
        block.start(delay) { [weak self] in self?.retryBlocked = false }
    }

    public func retryRefresh() {
        recheck()
        guard presented, phase == .refreshFailed, !block.active else { return }
        refresh()
    }

    /// 30144 只重取卡片。显示新报价，用户重新确认前不会自动提交反馈。
    private func refresh() {
        guard let quote, let owner else { return }
        phase = .refreshing
        send(quote.refresh, owner) { [weak self] result in
            guard let self else { return }
            if case let .success(data, _, _) = result, let card = JSON.parse(data),
               let fresh = ProductFeedbackQuote(product: card, showingSingleRebate: false),
               fresh.platform == quote.platform, fresh.productKey == quote.productKey, fresh.linkId != quote.linkId {
                applyRefresh(card, quote)
                if let current = currentQuote(), current.platform == quote.platform,
                   current.productKey == quote.productKey, current.linkId != quote.linkId {
                    showReplacement(current)
                    return
                }
            }
            phase = .refreshFailed
            fail(result)
        }
    }

    private func showReplacement(_ current: ProductFeedbackQuote) {
        quote = current
        pending = nil
        error = nil
        replacement = current
        phase = .editing
    }
}

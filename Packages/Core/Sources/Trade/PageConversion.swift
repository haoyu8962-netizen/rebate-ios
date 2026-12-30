import CouliNetwork
import Foundation
import Generated

/// 04 §8.4：网页没有 link_id，只能选一种输入。平台缺失的商品由 getProduct 解析，客户端不拆商品键。
public struct PageConversion: Sendable, Equatable {
    public enum Input: Equatable, Sendable {
        case product(key: String, itemRef: String?)
        case url(String)
    }

    public let input: Input
    public let platform: String?
    public let spm: String?

    public init(input: Input, platform: String?, spm: String?) {
        self.input = input
        self.platform = platform
        self.spm = spm
    }

    func body(platform: String) -> String {
        var fields: TradeObject = [
            "scene": "h5", "platform": platform, "installed": TradeConstants.installedUnknown,
        ]
        switch input {
        case let .product(key, itemRef):
            fields["product_key"] = key
            fields["item_ref"] = itemRef
        case let .url(url):
            fields["url"] = url
        }
        fields["spm"] = spm
        return TJSON.encode(fields)
    }

    func lookup() -> ApiCall? {
        guard case let .product(key, itemRef) = input else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let query = itemRef?.addingPercentEncoding(withAllowedCharacters: allowed).map { "item_ref=" + $0 }
        return ApiCall(operationId: TradeOperations.getProduct, pathParams: ["product_key": key], query: query)
    }

    func card(resolved: TradeObject? = nil) -> TradeObject? {
        guard let platform = platform ?? TJSON.string(resolved?["platform"]),
              let known = Platform(rawValue: platform), known != .unknown else { return nil }
        var card: TradeObject = ["platform": platform]
        if case let .product(key, _) = input {
            if let resolved {
                guard key == TJSON.string(resolved["product_key"]) else { return nil }
                for field in ["availability", "title", "final_price_fen", "rebate_max_fen", "coupon_fen"] {
                    card[field] = resolved[field]
                }
            }
            card["product_key"] = key
        }
        return card
    }
}

public enum PageConversionResult: Equatable, Sendable {
    case jump(jumped: Bool, step: String)
    case cancelled
    case loginRequired
    case failed

    static func from(_ outcome: JumpOutcome) -> Self {
        if outcome.cancelled {
            return .cancelled
        }
        guard !outcome.stopped, !outcome.expired, let step = outcome.run.executed.last else { return .failed }
        let requested = [JumpTypes.finalOpened, JumpTypes.finalBrowser, JumpTypes.finalCopied]
            .contains(outcome.run.final)
        return .jump(jumped: requested, step: step)
    }
}

/// 每次网页调用有独立的发起页、回调和临时购买记录。网页和令牌不写入 Router。
@MainActor
final class PageConversionCall {
    let input: PageConversion
    let source: JumpSource
    let isCurrent: @MainActor () -> Bool
    private var reply: CheckedContinuation<PageConversionResult, Never>?

    init(
        input: PageConversion, source: JumpSource, isCurrent: @escaping @MainActor () -> Bool,
        reply: CheckedContinuation<PageConversionResult, Never>
    ) {
        self.input = input
        self.source = source
        self.isCurrent = isCurrent
        self.reply = reply
    }

    var valid: Bool {
        reply != nil && isCurrent()
    }

    func finish(_ result: PageConversionResult) {
        let previous = reply
        reply = nil
        previous?.resume(returning: result)
    }
}

extension OpenPurchaseController {
    public var isPageConversion: Bool {
        conversion != nil
    }

    /// 调用者在桥销毁时取消工作任务，路由出栈时也会同步 leave。专用控制器只能使用一次。
    public func convertAndOpen(
        _ input: PageConversion, isCurrent: @escaping @MainActor () -> Bool
    ) async -> PageConversionResult {
        guard conversion == nil, current == nil, foreground, canTap, isCurrent() else { return .failed }
        guard !env.basicMode(), env.loggedIn() else { return .loginRequired }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                guard !Task.isCancelled else {
                    reply.resume(returning: .cancelled)
                    return
                }
                let call = PageConversionCall(input: input, source: captureSource(), isCurrent: isCurrent, reply: reply)
                conversion = call
                if input.platform == nil {
                    resolveProduct(call)
                } else {
                    beginConversion(call, resolved: nil)
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.leave() }
        }
    }

    private func resolveProduct(_ call: PageConversionCall) {
        guard let lookup = call.input.lookup() else {
            call.finish(.failed)
            return
        }
        request += 1
        state.loadingTicket = request
        state.phase = .loading
        Task { @MainActor [weak self] in
            guard let self, call.valid, !left, state.phase == .loading else {
                call.finish(.failed)
                return
            }
            let result = await calls.send(lookup, group: Self.openGroup, expected: call.source.request)
            guard !left, state.phase == .loading else { return }
            state.phase = .idle
            guard case let .success(data, _, _) = result, let item = TJSON.parse(data) else {
                call.finish(.failed)
                return
            }
            beginConversion(call, resolved: item)
        }
    }

    private func beginConversion(_ call: PageConversionCall, resolved: TradeObject?) {
        guard originCurrent(call.source.origin), foreground, !left, env.loggedIn(), !env.basicMode(),
              let product = call.input.card(resolved: resolved) else {
            call.finish(.failed)
            return
        }
        buy(product, spm: call.input.spm, userAuthRetry: false, source: call.source)
        endConversionIfIdle()
    }

    /// 调用点均在一次同步状态变更的末尾，不能在「加载→确认→取提示→执行」的中间交回网页。
    func endConversionIfIdle(_ result: PageConversionResult = .failed) {
        guard let conversion, !transactionBusy, authResume == nil else { return }
        conversion.finish(result)
    }

    func pageEnteredBackground() {
        guard let conversion, executingJump == nil, authContext == nil, authResume == nil else { return }
        if state.phase == .loading || ready != nil {
            ready = nil
            conversion.finish(.cancelled)
            calls.cancel(group: Self.openGroup)
        }
    }
}

extension PurchaseAttempt {
    var apiCall: ApiCall {
        if let shop {
            return ApiCall(operationId: TradeOperations.openProductShop, pathParams: ["product_key": shop.productKey],
                           body: body, idempotencyKey: key)
        }
        guard let linkId else {
            return ApiCall(operationId: TradeOperations.convertLink, body: body, idempotencyKey: key)
        }
        return ApiCall(
            operationId: TradeOperations.openLink, pathParams: ["link_id": linkId], body: body, idempotencyKey: key
        )
    }

    func responseLink(_ data: TradeObject, replacement: String?) -> String? {
        if let linkId {
            return replacement ?? linkId
        }
        guard let converted = TJSON.string(data["link_id"]), !converted.isEmpty else { return nil }
        return replacement ?? converted
    }
}

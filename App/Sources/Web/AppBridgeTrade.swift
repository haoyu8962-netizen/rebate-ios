import BridgeHost
import Foundation
import Trade

extension AppBridgeServices: BridgeTradeActions {
    func authorizePlatform(_ platform: String, isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome {
        guard let trade = web?.trade, hasCurrentPage, let container, isCurrent(),
              trade.canBeginOnPage(container) else { return .fail(BridgeCode.nativeError) }
        guard trade.loggedIn else { return .fail(BridgeCode.notLoggedIn) }
        guard AuthManageController.platforms.contains(platform) else { return .fail(BridgeCode.notSupported) }
        guard !trade.transactionBusy else { return .fail(BridgeCode.tradeBusy) }
        let current = { @MainActor [weak self] in self?.hasCurrentPage == true && isCurrent() }
        let result = await trade.authorizeFromPage(container, platform: platform, isCurrent: current)
        guard current() else { return .fail(BridgeCode.nativeError) }
        switch result {
        case let .binding(status): return .ok(["status": status.rawValue])
        case .cancelled: return .fail(BridgeCode.cancelled)
        case .failed: return .fail(BridgeCode.nativeError)
        }
    }
}

extension AppBridgeServices {
    func convertAndOpen(
        _ params: [String: Any], isCurrent: @escaping @MainActor () -> Bool
    ) async -> BridgeOutcome {
        guard let web, let trade = web.trade, let container, hasCurrentPage, isCurrent(),
              trade.canBeginOnPage(container), let page = web.routing.router.path.last else {
            return .fail(BridgeCode.nativeError)
        }
        guard trade.loggedIn else { return .fail(BridgeCode.notLoggedIn) }
        guard !trade.transactionBusy else { return .fail(BridgeCode.tradeBusy) }
        guard let request = conversionRequest(params) else { return .fail(BridgeCode.invalidParams) }
        let controller = trade.makePurchase(
            for: page,
            fromWeb: true,
            updateCard: { _, _ in },
            refetchCard: { _, _, _ in }
        )
        web.pageTrade.present(controller, trade: trade, id: container)
        defer {
            trade.finishPageTransaction(container, controller: controller)
            web.pageTrade.close(controller)
        }
        let current = { @MainActor [weak self] in
            guard let self, hasCurrentPage, isCurrent() else { return false }
            // 等待版本、确认和外跳期间，配置可能已撤销这个平台的链接。
            return conversionRequest(params) == request
        }
        let result = await controller.convertAndOpen(request, isCurrent: current)
        guard current() else { return .fail(BridgeCode.nativeError) }
        switch result {
        case let .jump(jumped, step): return .ok(["jumped": jumped, "step": step])
        case .cancelled: return .fail(BridgeCode.cancelled)
        case .loginRequired: return .fail(BridgeCode.notLoggedIn)
        case .failed: return .fail(BridgeCode.nativeError)
        }
    }

    /// 不把网页给的 URL 当外跳地址。只提交命中当前商品/推广规则且平台唯一的 HTTPS 链接。
    func conversionRequest(_ params: [String: Any]) -> PageConversion? {
        let platform = params["platform"] as? String
        let spm = params["spm"] as? String
        if let key = params["product_key"] as? String, params["url"] == nil {
            return PageConversion(input: .product(key: key, itemRef: params["item_ref"] as? String),
                                  platform: platform, spm: spm)
        }
        guard let web, params["product_key"] == nil, params["item_ref"] == nil,
              let url = params["url"] as? String, !url.contains("\\"), !url.contains(where: \.isWhitespace),
              var parts = URLComponents(string: url), parts.user == nil, parts.password == nil,
              let target = NormalizedURL.parse(url), target.port == nil else { return nil }
        let rules = web.externalPolicy.table(json: web.linkPatternsJson)
        let hits = rules.matches(target)
            .filter { $0.category == LinkCategory.product || $0.category == LinkCategory.promo }
        let platforms = Set(hits.map(\.platform))
        guard platforms.count == 1, let matched = platforms.first,
              platform == nil || platform == matched else { return nil }
        parts.fragment = nil
        guard let safeURL = parts.string else { return nil }
        return PageConversion(input: .url(safeURL), platform: matched, spm: spm)
    }
}

import Foundation

/// 只有真实的可信页面可以发起交易。桥完成后只回契约字段，凭据及跳转方案留在原生进程。
@MainActor
public protocol BridgeTradeActions: BridgePageActions {
    func convertAndOpen(_ params: [String: Any], isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome
    func authorizePlatform(_ platform: String, isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome
}

extension BridgeHost {
    private static let transactionMethods: Set<String> = ["trade.authorize", "trade.convertAndOpen"]

    func supportsTrade(_ method: String) -> Bool {
        !Self.transactionMethods.contains(method) || services is BridgeTradeActions
    }

    func dispatchTrade(_ method: String, _ params: [String: Any], owner: BridgeCallOwner) async -> BridgeOutcome {
        guard Self.transactionMethods.contains(method) else { return .fail(BridgeCode.notSupported) }
        guard let actions = services as? BridgeTradeActions, actions.hasCurrentPage else {
            return .fail(BridgeCode.nativeError)
        }
        let valid = actionValidity(method, owner)
        guard valid() else { return .fail(BridgeCode.nativeError) }
        if method == "trade.convertAndOpen" {
            return await actions.convertAndOpen(params, isCurrent: valid)
        }
        guard let platform = JSONKind.string(params, "platform") else { return .fail(BridgeCode.invalidParams) }
        return await actions.authorizePlatform(platform, isCurrent: valid)
    }
}

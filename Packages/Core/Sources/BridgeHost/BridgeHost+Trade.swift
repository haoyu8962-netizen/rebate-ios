import Foundation

/// 只有真实的可信页面可以发起交易。桥完成后只回契约字段，凭据及跳转方案留在原生进程。
@MainActor
public protocol BridgeTradeActions: BridgePageActions {
    func authorizePlatform(_ platform: String, isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome
}

extension BridgeHost {
    func supportsTrade(_ method: String) -> Bool {
        method != "trade.authorize" || services is BridgeTradeActions
    }

    func dispatchTrade(_ method: String, _ params: [String: Any], owner: BridgeCallOwner) async -> BridgeOutcome {
        guard method == "trade.authorize" else { return .fail(BridgeCode.notSupported) }
        guard let actions = services as? BridgeTradeActions, actions.hasCurrentPage else {
            return .fail(BridgeCode.nativeError)
        }
        let valid = actionValidity(method, owner)
        guard valid() else { return .fail(BridgeCode.nativeError) }
        guard let platform = JSONKind.string(params, "platform") else { return .fail(BridgeCode.invalidParams) }
        return await actions.authorizePlatform(platform, isCurrent: valid)
    }
}

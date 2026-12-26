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

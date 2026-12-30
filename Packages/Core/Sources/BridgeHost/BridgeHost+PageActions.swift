import Foundation

/// 有路由归属的可信页面才有这些原生出口。客服只接收有效性检查，网页的 entry 和 context 不下传。
@MainActor
public protocol BridgePageActions: AnyObject {
    var hasCurrentPage: Bool { get }
    func openSupport(isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome
    func openBrowser(_ url: String, isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome
}

extension BridgeHost {
    func actionValidity(_ method: String, _ owner: BridgeCallOwner) -> @MainActor () -> Bool {
        { [weak self] in
            guard let self, !Task.isCancelled, owner.validity.isValid, !disabledMethods().contains(method),
                  caller().update == BridgeUpdateState.supported else { return false }
            return stillOwned(generation: owner.generation, state: owner.state)
        }
    }

    func allowsDeviceAction(method: String, tapped: Bool, id: String, reply: (String?) -> Void) -> Bool {
        guard ["media.saveImage", "cs.open", "ext.openBrowser"].contains(method), !tapped else { return true }
        services.reportRejected(method: method, code: BridgeCode.gestureMissing)
        reply(BridgeProtocol.response(id: id, code: BridgeCode.gestureMissing))
        return false
    }

    func dispatchNavigation(
        _ method: String, _ params: [String: Any], _ readOnly: Bool, _ owner: BridgeCallOwner
    ) async -> BridgeOutcome {
        let route: String
        let target: [String: Any]
        if method == "trade.openProduct" {
            guard (services as? BridgePageActions)?.hasCurrentPage == true else {
                return .fail(BridgeCode.nativeError)
            }
            route = "ProductDetail"
            target = params
        } else {
            route = JSONKind.string(params, "route") ?? ""
            target = params["params"] as? [String: Any] ?? [:]
        }
        guard let json = JSONKind.encode(target) else { return .fail(BridgeCode.invalidParams) }
        // 目的地如果让本容器出栈（如 Home 清栈），本次调用仍按实际导航结论结算。
        return await performNavigation(owner) {
            await self.services.navOpen(route: route, paramsJson: json, readOnlyPagesOnly: readOnly)
        }
    }

    func dispatchExternal(_ method: String, _ params: [String: Any], owner: BridgeCallOwner) async -> BridgeOutcome {
        guard let actions = services as? BridgePageActions, actions.hasCurrentPage else {
            return .fail(BridgeCode.nativeError)
        }
        let valid = actionValidity(method, owner)
        switch method {
        case "ext.openBrowser":
            return await actions.openBrowser(JSONKind.string(params, "url") ?? "", isCurrent: valid)
        case "cs.open":
            return await actions.openSupport(isCurrent: valid)
        default:
            return .fail(BridgeCode.notSupported)
        }
    }
}

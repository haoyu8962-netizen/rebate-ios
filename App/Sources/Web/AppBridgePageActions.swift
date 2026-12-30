import BridgeHost
import Foundation
import MeCore
import Router

extension AppBridgeServices: BridgePageActions {
    var hasCurrentPage: Bool {
        guard let web, let container, web.routing.router.path.last?.id == container,
              web.imagePreview.active == nil, !Task.isCancelled else { return false }
        return true
    }

    func openSupport(isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome {
        guard let web, let support = web.customerService, hasCurrentPage, isCurrent(),
              let route = web.routing.router.path.last?.route, web.routing.router.routes[route] != nil
        else { return .fail(BridgeCode.nativeError) }
        // 固定路由名只用于原生半屏。客服链接只取 kf.url，不拼 entry、context、账号或设备信息。
        let valid = { @MainActor [weak self] in self?.hasCurrentPage == true && isCurrent() }
        let opened = await support.openForBridge(from: route, isCurrent: valid)
        guard valid() else { return .fail(BridgeCode.nativeError) }
        return .ok(["opened": opened])
    }

    func openBrowser(_ url: String, isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome {
        guard let web, hasCurrentPage, isCurrent() else { return .fail(BridgeCode.nativeError) }
        // 版本检查期间配置可能变更。临交系统前再判最新的联盟、商品与推广链接表。
        let table = web.externalPolicy.table(json: web.linkPatternsJson)
        guard !table.isEmpty, let target = URL(string: url), target.scheme == "https", target.host?.isEmpty == false,
              target.user == nil, target.password == nil,
              web.externalPolicy.canOpenInBrowser(url: url, table: table) else { return .fail(BridgeCode.notAllowed) }
        let opened = await web.openSystemBrowser(url)
        return opened && hasCurrentPage && isCurrent() ? .ok() : .fail(BridgeCode.nativeError)
    }
}

import BridgeHost
import Foundation
import Generated
import Router

/// 先按本端登记表校验运营配置，再交给 Router 跑当前会话和版本守卫。错误目标不能把有问题的参数静默丢掉。
@MainActor
enum ConfiguredTarget {
    static func request(_ raw: [String: Any], routes: [String: RouteSpec], version: String,
                        targets: RouteTargetAllowlist,
                        external: ((String) -> Bool)? = nil) -> RouteRequest? {
        guard let name = raw["route"] as? String, let spec = routes[name],
              !spec.debugOnly, spec.entries.contains(.inApp), let minimum = AppRouting.gatedSinceIOS(name, spec),
              let plain = version.split(separator: "-", maxSplits: 1).first,
              AppMe.versionAtLeast(String(plain), minimum),
              let params = (raw["params"] ?? [String: Any]()) as? [String: Any],
              let values = JSONValue.object(from: params),
              RouteParamValidator.isValid(values, spec: spec),
              RouteTargetCheck.isAllowed(route: name, params: values, allowlist: targets, source: .inApp)
        else { return nil }
        if name == RoutePolicy.externalPage {
            guard let url = values["url"]?.stringValue, external?(url) == true else { return nil }
        }
        return RouteRequest(route: name, values: values, from: .inApp)
    }
}

extension AppSearch {
    /// 关键词直达（F-PROD-03）：外链还须通过联盟域名规则。未通过时继续普通商品搜索，不尝试打开页面。
    func openShortcut(_ target: [String: Any], origin: UUID) -> Bool {
        guard let web = share.web, web.routing.router.path.last?.id == origin,
              web.routing.router.path.last?.readonly == false,
              web.privacy.state.decision == .consented else { return false }
        let routing = web.routing
        guard let request = ConfiguredTarget.request(
            target, routes: routing.router.routes, version: AppRouting.appVersion, targets: routing.allowedTargets,
            external: { url in
                let rules = web.externalPolicy.table(json: web.linkPatternsJson)
                return web.externalPolicy.canOpenInBrowser(url: url, table: rules)
            }
        ) else { return false }
        let result = EntryGuard.decide(request: request, state: routing.guardState, routes: routing.router.routes)
        guard result.opensPage || result.isPrerequisite else { return false }
        routing.router.open(request)
        return true
    }
}

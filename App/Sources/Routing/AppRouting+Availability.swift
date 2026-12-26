import Generated
import MeCore

extension AppRouting {
    /// 本构建可用的路由表：Release 只有 Routes.all（本地发布闸关着的按未发布，见 markLocalGates）；
    /// Debug / Staging 并入 debug_only 路由与路由可用性覆盖（见 mergeDebugTables；Staging 下包里看不到 DEBUG）。
    static var routeTable: [String: RouteSpec] {
        var table = Routes.all
        markLocalGates(&table)
        mergeDebugTables(&table)
        return table
    }

    /// 本端发布闸（D10-2903 ②(b)）：契约 since.ios 已填、本端开门另归别的单的路由，按闸给出本端的 since.ios
    /// （闸为 nil = 本端未发布；契约本身为 nil 时仍是 nil）。DeleteAccount 随 1.0.0 发布，仍须满足契约最低版本。
    /// 设置页判据 `AppMe.availableRoutes` 与路由表 `routeTable` 共用这一处。
    static func gatedSinceIOS(_ name: String, _ spec: RouteSpec) -> String? {
        guard name == DeleteAccountController.route else { return spec.sinceIOS }
        guard let since = spec.sinceIOS, let local = DeleteAccountEntry.sinceIOS else { return nil }
        return AppMe.versionAtLeast(since, local) ? since : local
    }

    /// Debug / Staging：并入 debug_only 路由（Staging 下包里看不到 DEBUG），再按启动参数 `-CouliRouteAvailable <路由名,…>` 把本端已有页面、
    /// since.ios 为 null 的路由当作本端可用（APP-13s F1 路由可用性覆盖，DebugRouteAvailability）。Release 什么都不做。
    static func mergeDebugTables(_ table: inout [String: RouteSpec]) {
        #if DEBUG
        table.merge(DebugOnlyRoutes.all) { current, _ in current }
        DebugRouteAvailability.apply(&table)
        #endif
    }

    static func markLocalGates(_ table: inout [String: RouteSpec]) {
        for (name, spec) in table {
            let since = gatedSinceIOS(name, spec)
            if since != spec.sinceIOS {
                table[name] = spec.withSinceIOS(since)
            }
        }
    }
}

extension RouteSpec {
    /// 换掉 since.ios、其余不变的副本（本地发布闸；Debug 的路由可用性覆盖 DebugRouteAvailability 也用它）。
    func withSinceIOS(_ since: String?) -> RouteSpec {
        RouteSpec(
            name: name, kind: kind, auth: auth, sinceIOS: since, entries: entries,
            h5Path: h5Path, debugOnly: debugOnly, agentGuide: agentGuide,
            agentGuideAccount: agentGuideAccount, params: params,
            requiredParams: requiredParams, additionalParams: additionalParams
        )
    }
}

#if DEBUG
import Foundation
import Generated

/// 路由可用性覆盖（APP-13s F1；只在 Debug / Staging 编译，Release 制品里不存在）。启动参数
/// `-CouliRouteAvailable ProductShare`（多个用逗号分隔）：本端已有页面处理器、契约 since.ios 仍为 null 的路由，在本构建的路由表里
/// 按本端可用处理（since.ios 记为 0.0.0），EntryGuard 照常检查登录、绑手机等前置后放行；没带参数时路由表与 Release 同口径。
/// 契约正式给 since.ios 后由编排另开 CT 任务，届时不再需要这个覆盖。
enum DebugRouteAvailability {
    static let marker = "COULI_DEBUG_ROUTE_AVAILABILITY_APP13S_IOS_6c1f3e"
    /// 启动参数（经 UserDefaults 参数域读值）。
    static let defaultsKey = "CouliRouteAvailable"
    /// 覆盖后的 since.ios。
    static let overriddenSince = "0.0.0"

    static func configureRankings(_ features: inout [String: Any]) {
        if ProcessInfo.processInfo.arguments.contains(DebugFakeLoginServer.launchArgument),
           DebugRouteAvailability.requested().contains(DiscoveryFeed.ranking) {
            features["rank_platforms"] = ["taobao", "jd", "pdd"]
        }
    }

    /// 参数里点名的路由名。
    static func requested(_ defaults: UserDefaults = .standard) -> [String] {
        (defaults.string(forKey: defaultsKey) ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// 把点名的、本端有页面、since.ios 为 null 的路由记为可用（其余不动）。
    @MainActor
    static func apply(_ table: inout [String: RouteSpec], requested names: [String] = requested()) {
        guard ProcessInfo.processInfo.arguments.contains(DebugFakeLoginServer.launchArgument) else { return }
        for name in names where [
            "ProductShare",
            "ShareHub",
            "LinkLanding",
            "DataCopy",
            "Reverify",
            "InviteBackfill",
            DiscoveryFeed.ranking,
            DiscoveryFeed.favorites,
        ].contains(name) {
            guard let spec = table[name], spec.sinceIOS == nil, RouteViewRegistry.builders[name] != nil else {
                continue
            }
            table[name] = spec.withSinceIOS(overriddenSince)
        }
    }
}
#endif

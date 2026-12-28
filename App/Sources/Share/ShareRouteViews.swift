import DesignSystem
import Product
import Router
import SwiftUI

/// 路由 ProductShare（APP-13s；params platform、product_key 必填，link_id 可选；routes.json auth=phone，entry in_app）。
/// 系统导航栏（标题 + 系统返回，可侧滑返回）；本页轻提示挂在这里。
struct ProductShareRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject private var search: AppSearch

    var body: some View {
        ProductShareRouteContent(share: search.share, destination: destination)
    }
}

private struct ProductShareRouteContent: View {
    /// StateObject 的初始值只在页面第一次出现时求值：一个路由目的地只有一个执行器（= 一个幂等键；出栈时由 AppShare leave）。
    @StateObject private var config: ProductSharePageConfig

    init(share: AppShare, destination: RouteDestination) {
        _config = StateObject(wrappedValue: share.page(destination))
    }

    var body: some View {
        ProductShareScreen(config: config, previewModifier: PermissionAlerts(inPreview: true))
            .couliToast($config.toast)
            #if DEBUG && targetEnvironment(simulator)
            .overlay {
                if DebugShareCopy.requested {
                    DebugShareCopyProbe(config: config)
                }
            }
            #endif
    }
}

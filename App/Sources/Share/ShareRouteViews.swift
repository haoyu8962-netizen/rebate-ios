import DesignSystem
import Product
import Router
import SwiftUI

/// 路由 ProductShare（APP-13s；params platform、product_key 必填，link_id 可选；routes.json auth=phone，entry in_app）。
/// 系统导航栏（标题 + 系统返回，可侧滑返回）；本页轻提示（已复制）挂在这里。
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
        ProductShareScreen(config: config, previewModifier: SharePreviewPermissions())
            .couliToast($config.toast)
    }
}

/// 大图是独立的全屏展示层。复用全局权限状态和说明，避免对话框出现在预览背后。
private struct SharePreviewPermissions: ViewModifier {
    @EnvironmentObject private var permissions: AppPermissions

    func body(content: Content) -> some View {
        content
            .couliDialog(isPresented: permissions.rationale != nil) { permissions.rationaleDialog }
            .couliDialog(isPresented: permissions.settingsGuide != nil) { permissions.settingsGuideDialog }
    }
}

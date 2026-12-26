import DesignSystem
import Login
import Router
import SwiftUI

/// 路由 Login（APP-05a）：登录页（Features/Login 的 LoginView）。`destination.fromForceUpdatePage` 是 APP-02c 已有的
/// 「从强更页进入」内部来源标记（routes.json 的 Login.params 没有这个参数，不进路由参数，rule-gaps ROUTE-01）。
/// 用自己的顶栏（关闭 / 返回），系统导航栏隐藏。
struct LoginRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject private var login: AppLogin

    var body: some View {
        LoginView(config: login.pageConfig(restricted: destination.fromForceUpdatePage))
            .toolbar(.hidden, for: .navigationBar)
            .navigationBarBackButtonHidden(true)
            .id(destination.id)
            .onDisappear {
                // 登录离栈完成后再推引导，避免 NavigationStack 在返回动画中收到第二次路径更新。
                guard let guide = login.bindGuide,
                      !login.routing.router.path.contains(where: { $0.route == RoutePolicy.login }) else { return }
                login.goBindPhone(guide.id)
            }
    }
}

/// 路由 BindPhone（APP-05b）：Features/Login 的绑手机页。一个导航实例一份执行器（AppLogin 按 RouteDestination.id 缓存，出栈、会话换代时
/// 在同步出口作废）。用自己的顶栏，系统导航栏隐藏。
struct BindPhoneRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject private var login: AppLogin

    var body: some View {
        let guided = login.guidedBinding == destination.id
        BindPhoneScreen(entry: login.bindEntry(for: destination), texts: login.texts, guided: guided)
            .toolbar(.hidden, for: .navigationBar)
            .navigationBarBackButtonHidden(true)
            .debugRouteMarker(destination)
    }
}

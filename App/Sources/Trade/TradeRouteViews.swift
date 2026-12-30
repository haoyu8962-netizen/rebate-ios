import Purchase
import Router
import SwiftUI

/// 路由 AuthManage（APP-06b；routes.json auth=login，entry in_app / push）：授权管理页（Features/Purchase 的 AuthManageScreen）。
/// 返回与侧滑均由系统导航栈处理。进入页面不自动发起授权（共性第 14 条）。
struct AuthManageRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject private var search: AppSearch

    var body: some View {
        if let trade = search.trade {
            AuthManageRouteContent(
                trade: trade, destination: destination, authorization: search.share.authorization(for: destination.id)
            )
        }
    }
}

private struct AuthManageRouteContent: View {
    /// StateObject 的初始值只在页面第一次出现时求值：一个路由目的地只有一个执行器（出栈时由 AppTrade leave）。
    @StateObject private var config: AuthManagePageConfig
    private let authorization: ShareAuthorizationReturn?

    init(trade: AppTrade, destination: RouteDestination, authorization: ShareAuthorizationReturn?) {
        self.authorization = authorization
        _config = StateObject(wrappedValue: trade.authManagePage(destination))
    }

    var body: some View {
        if let authorization {
            ShareAuthorizationProgress(config: config, authorization: authorization)
        } else {
            AuthManageScreen(config: config)
        }
    }
}

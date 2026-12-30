import DesignSystem
import Me
import MeCore
import Router
import SwiftUI

/// 路由 Me（「我的」Tab 根，APP-12）：Features/Me 的 MeTabScreen；执行器每一次进入一个（AppMe.tabHost）。
struct MeTabRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject private var me: AppMe

    var body: some View {
        MeTabScreen(host: me.tabHost, mask: me.mask, scroll: me.scroll) { fallback, reload in
            AnyView(PlacementView(destination: destination.id, slot: .me, reload: reload, fallback: fallback))
        }
        .toolbar(.hidden, for: .navigationBar)
        .debugRouteMarker(destination)
    }
}

/// 设置、隐私中心、关于、封禁说明、申诉（APP-12）：一个导航实例只建一次执行器（AppMe 按 RouteDestination.id 缓存，出栈时作废）。系统导航栏
/// （行内标题、系统返回）；封禁版式与确认框显示期间隐藏返回。
struct MeRouteView: View {
    let destination: RouteDestination
    @EnvironmentObject private var me: AppMe

    var body: some View {
        Group {
            if let entry = me.entry(for: destination) {
                entry.screen()
            }
        }
        .debugRouteMarker(destination)
    }
}

/// 统一客服出口的半屏（系统 `.sheet` + presentationDetents，brief §3 iOS）与「撤回没有生效」提示（应用级，盖在当前可见界面上，鸿蒙 R2-04）。
struct MeOverlays: ViewModifier {
    @ObservedObject var cs: CustomerServiceEntry
    @ObservedObject var withdraw: MeWithdrawState
    let me: AppMe

    // 绑定创建时的客服页，旧页面迟到的下滑回调不得关闭新页面。
    var serviceSheet: Binding<CsSheet?> {
        let presented = cs.sheet
        return Binding(get: { presented }, set: { value in
            if value == nil, let presented {
                cs.dismiss(presented.serial)
            }
        })
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: serviceSheet) { sheet in
                CsSheetView(entry: cs, sheet: sheet, texts: me.deps.texts)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .modifier(CleanupAlert(withdraw: withdraw, me: me, eligible: true))
            }
            .modifier(CleanupAlert(withdraw: withdraw, me: me, eligible: cs.sheet == nil))
    }
}

/// 重试可能在同一轮里再次失败。以失败编号区分提示，过期的关闭动作不会消耗新提示。
private struct CleanupAlert: ViewModifier {
    @ObservedObject var withdraw: MeWithdrawState
    let me: AppMe
    let eligible: Bool

    func body(content: Content) -> some View {
        let failure = eligible ? withdraw.failed : nil
        return content
            .allowsHitTesting(failure == nil)
            .accessibilityHidden(failure != nil)
            .background {
                CleanupPresentation(failure: failure, me: me)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    /// 只有显式要求路由探针的测试才挂载只读标记。普通调试时读屏也应读到真实页面。
    @ViewBuilder
    func debugRouteMarker(_ destination: RouteDestination) -> some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-CouliDebugRouteMarkers") {
            overlay(alignment: .topLeading) {
                VStack(spacing: 0) {
                    Text(verbatim: destination.route ?? "")
                        .accessibilityIdentifier("route.placeholder.name")
                    if destination.fromForceUpdatePage {
                        Text(verbatim: "from force update")
                            .accessibilityIdentifier("route.placeholder.restricted")
                    }
                }
                .couliFont(.caption)
                .foregroundColor(.clear)
                .allowsHitTesting(false)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}

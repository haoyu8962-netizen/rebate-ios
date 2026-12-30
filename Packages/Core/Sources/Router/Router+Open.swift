import Foundation
import Generated

extension Router {
    @discardableResult
    func open(_ request: RouteRequest, state: GuardState) -> GuardDecision {
        // 已停用的路由（找回订单）先换成新落点，守卫、登记与执行都按新路由走。
        let request = RoutePolicy.retiring(request)
        // 推送兜底改落 Messages 时，登记与执行都针对实际目标 Messages（清空参数），不登记被拒绝的原始目标（R1-02）。
        // 原始目标是敏感动作（BR-ID-10「不适用的动作」）时同样如此（第 2 轮评审 R2-02）：敏感原目标本身从不登记，
        // 但兜底的 Messages 要登记，登录后落到 Messages（BR-ID-10 推送兜底与登录后落点）。
        // 是否禁止登记由 `remember` 按实际目标判断。
        let (decision, target) = EntryGuard.decideWithTarget(request: request, state: state, routes: routes)
        purgeAgentPendingIfPrivacyBlocked(state)
        reportBlockedPush(request, target: target)
        apply(decision, for: target)
        return decision
    }

    /// 只在实际执行时记，预判、过期回查，以及因版本检查未知改去 Messages 不记。
    func reportBlockedPush(_ request: RouteRequest, target: RouteRequest) {
        guard request.sourceKind == .push, request.route != target.route,
              target.route == RoutePolicy.messages, let spec = routes[request.route],
              !spec.entries.contains(.push) else { return }
        reportEntryBlocked(request.route, entry: .push)
    }

    func reportRejectedEntry(_ decision: GuardDecision, request: RouteRequest) {
        switch decision.reason {
        case GuardReason.entryNotAllowed, GuardReason.agentRouteNotAllowed, GuardReason.agentParamsNotAllowed:
            reportEntryBlocked(request.route, entry: request.sourceKind.entry)
        default:
            break
        }
    }

    /// 无效引导卡仅显示降级文案，未发生点击，不经过 open，也不触发登录、授权等流程。
    public func reportBlockedGuide(_ route: String) {
        reportEntryBlocked(route, entry: .inApp)
    }

    private func reportEntryBlocked(_ route: String, entry: RouteEntry) {
        guard let spec = Routes.spec(route), !spec.debugOnly else { return }
        onEntryBlocked?(spec.name, entry)
    }

    /// 打开结论：推送兜底的 Messages 不带原请求的参数；资金与实名页面丢弃全部参数（03 §4.4）。
    func showOpened(_ decision: GuardDecision, for request: RouteRequest) {
        guard let route = decision.route else { return }
        if route == "InviteLink" {
            if decision.kind == .open, request.sourceKind == .deeplink,
               let code = EntryGuard.effectiveParams(request)["code"]?.stringValue {
                onInviteLink?(code)
            }
            return
        }
        // 资金与实名页面带参数打开：参数已丢弃，通知 App 记 route_params_dropped（只有路由名与个数，AC-S1-81 ⑫；APP-09 iOS I07）
        if route == request.route, RoutePolicy.paramsDroppedRoutes.contains(route), !request.paramValues.isEmpty {
            onParamsDropped?(route, request.paramValues.count)
        }
        show(RouteDestination(
            route: route,
            params: route == request.route ? EntryGuard.effectiveParams(request) : [:],
            readonly: decision.kind == .openReadonly
        ))
    }
}

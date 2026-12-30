import Router

/// 入口在使用过程中下线时，返回进入助手前的标签。不要覆盖正在看的协议、登录或强更页。
struct AgentTabReturn {
    private var previous = ShellTab.home
    private var wasOpen = false

    mutating func observe(tab: ShellTab, available: Bool, covered: Bool) -> ShellTab? {
        guard tab == .agent else {
            previous = tab
            wasOpen = false
            return nil
        }
        if available {
            wasOpen = true
            return nil
        }
        // 直接打开未开放的会话仍由原有的不可用页解释。只处理可用变为不可用的情况。
        guard wasOpen, !covered else { return nil }
        wasOpen = false
        return previous
    }
}

extension AppRouting {
    /// 用户身份可能已改变。自动返回不能为旧订单页新建登录待办。
    func returnFromAgent(to tab: ShellTab) {
        let state = guardState
        for target in [tab, .home] {
            let request = RouteRequest(route: target.route, from: .inApp)
            let decision = EntryGuard.decide(request: request, state: state)
            guard decision.opensPage, decision.route == target.route else { continue }
            _ = selectTab(target)
            return
        }
    }
}

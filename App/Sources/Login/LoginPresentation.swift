import Router
import SwiftUI

/// Router 仍持有完整路径。登录入口作为模态分界，后续协议、帮助属于该模态。
struct LoginPresentation {
    let base: [RouteDestination]
    let login: RouteDestination?
    let pages: [RouteDestination]

    init(_ path: [RouteDestination]) {
        guard let index = path.firstIndex(where: { $0.route == RoutePolicy.login }) else {
            base = path
            login = nil
            pages = []
            return
        }
        base = Array(path.prefix(index))
        login = path[index]
        pages = Array(path.dropFirst(index + 1).prefix { $0.route != RoutePolicy.login })
    }

    /// 系统返回只接收从当前栈顶退出的页面。旧动画晚到时不能覆盖登录完成或另一次打开的路由。
    func returning(to ids: [UUID], current: [RouteDestination]) -> [RouteDestination]? {
        guard let login, ids.count < pages.count, pages.map(\.id).starts(with: ids),
              current == base + [login] + pages else { return nil }
        return Array(current.prefix(base.count + 1 + ids.count))
    }
}

extension Router {
    @MainActor var primaryNavigation: Binding<[RouteDestination]> {
        let presentation = LoginPresentation(path)
        return Binding(get: { presentation.base }, set: { [weak self] newBase in
            guard let self, presentation.login == nil, path == presentation.base,
                  path != newBase else { return }
            path = newBase
        })
    }

    @MainActor var presentedLogin: Binding<RouteDestination?> {
        let presented = LoginPresentation(path).login
        return Binding(get: { presented }, set: { [weak self] newValue in
            guard let self, let presented, newValue == nil, path.last?.id == presented.id else { return }
            path.removeLast()
        })
    }
}

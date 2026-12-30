import DesignSystem
import MeCore
import Router
import SwiftUI

/// 根页面与全屏登录可能同时在视图树里。显示和回写时都以 Router 当前的登录实例为准。
@MainActor
struct LoginOverlayScope {
    let router: Router
    let loginID: UUID?

    var active: Bool {
        router.path.first(where: { $0.route == RoutePolicy.login })?.id == loginID
    }

    func customerService(_ entry: CustomerServiceEntry) -> Binding<CsSheet?> {
        let serial = active ? entry.sheet?.serial : nil
        return Binding(get: { active ? entry.sheet : nil }, set: { value in
            guard active, value == nil, let serial else { return }
            // dismiss 也核对编号。旧半屏的系统下滑回调不能关闭后来打开的新半屏。
            entry.dismiss(serial)
        })
    }

    func notice(_ login: AppLogin) -> Binding<CouliToastMessage?> {
        let id = active ? login.toast?.id : nil
        return Binding(get: { active ? login.toast : nil }, set: { value in
            guard active, value == nil, let id, login.toast?.id == id else { return }
            login.toast = nil
        })
    }
}

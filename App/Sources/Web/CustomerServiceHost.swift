import BridgeHost
import CouliNetwork
import Foundation
import Generated
import MeCore
import Router
import Web

/// 仅承接已上线的自有 H5 路由。控制器取自接收消息的宿主，发起页名称只来自 Router。
extension AppBridgeServices: CustomerServiceOpening {
    private var customerServiceRoute: String? {
        guard let web, let container, web.customerService != nil,
              web.privacy.routerPrivacy == .consented, web.network.source.credentialsReadableNow,
              let destination = web.routing.router.path.first(where: { $0.id == container }),
              !destination.readonly, !destination.fromForceUpdatePage,
              let route = destination.route, let spec = Routes.all[route], spec.kind == .h5 || route == AppWeb.page,
              spec.sinceIOS != nil, !spec.debugOnly else { return nil }
        return spec.name
    }

    var supportsCustomerService: Bool {
        customerServiceRoute != nil
    }

    func prepareCustomerService(origin: String, ui: any BridgeUI) -> BridgeCustomerServiceCall? {
        guard let web, let container, let route = customerServiceRoute,
              web.routing.router.path.last?.id == container, let entry = web.customerService,
              let page = ui as? TrustedWebController, let visible = page.customerServiceVisibility(origin: origin),
              entry.sheet == nil, !web.customerServiceObscured else { return nil }
        let front = web.routeLifetimes.frontGeneration
        let owner = web.customerServiceOwner
        guard owner.known else { return nil }
        let ownsPage = { @MainActor [weak self, weak web, weak entry] in
            guard let self, let web, let entry, entry === web.customerService,
                  web.routeLifetimes.frontGeneration == front, web.routing.router.path.last?.id == container,
                  customerServiceRoute == route, !web.webAuth.hasPendingClear else { return false }
            return web.customerServiceOwner == owner
        }
        return { @MainActor [weak web, weak entry] isCurrent in
            guard let web, let entry else { return nil }
            let active = { @MainActor in
                isCurrent() && ownsPage() && visible() && !web.customerServiceObscured && entry.sheet == nil
            }
            guard active() else { return nil }
            let opened = await entry.openForBridge(from: route, isCurrent: active)
            // 打开微信本身就可能让当前场景退到后台。失败时则必须由本次操作显示原生半屏。
            guard isCurrent(), ownsPage(), opened || entry.sheet?.fromRoute == route else { return nil }
            return opened
        }
    }
}

private extension AppWeb {
    var customerServiceOwner: IdentitySnapshot {
        network.client.identitySnapshot(credentialsReadable: network.source.credentialsReadableNow)
    }

    var customerServiceObscured: Bool {
        privacy.isPrompting || permissions.rationale != nil || permissions.settingsGuide != nil ||
            login?.inviteFailedKey != nil || login?.bindGuide != nil || clipboard?.lookup != nil
    }
}

import CouliNetwork
import Foundation
import Login
import Router

/// BR-ID-11。一份授权周期一个 SDK。构造本对象、构造页面和隐私闸门以外的路径都不会初始化 SDK。
@MainActor
final class CarrierLoginRuntime {
    typealias Factory = @MainActor () -> (any AliyunCarrierSDK)?
    private let makeProvider: Factory
    private var provider: (any CarrierLoginProvider)?
    private var routeID: UUID?
    private weak var page: CarrierLoginSession?

    /// CAP-X-20 未交付的版本不含供应商二进制和接入配置，走短信登录。
    init(makeProvider: @escaping Factory = { nil }) {
        self.makeProvider = makeProvider
    }

    func consented() {
        guard ApiClient.supportsCarrierLogin, provider == nil else { return }
        provider = makeProvider().map { AliyunCarrierLogin(sdk: $0) }
    }

    func withdraw() {
        cancelPage()
        provider = nil
    }

    func cancelPage() {
        let previous = page
        page = nil
        routeID = nil
        previous?.cancel()
    }

    func session(route: UUID, allowed: @escaping @MainActor () -> Bool) -> CarrierLoginSession? {
        guard let provider, allowed() else { return nil }
        // SwiftUI 会多次求值同一条路由。不能让一次刷新把已经展示的授权页关闭或再次预取。
        if route == routeID, let page {
            return page
        }
        cancelPage()
        let session = CarrierLoginSession(provider: provider, allowed: { [weak self] in
            guard let self, routeID == route, self.provider != nil else { return false }
            return allowed()
        })
        routeID = route
        page = session
        return session
    }
}

extension AppLogin {
    func carrierSession() -> CarrierLoginSession? {
        guard let top = routing.router.path.last, top.route == RoutePolicy.login, !top.fromForceUpdatePage,
              routing.privacy.routerPrivacy == .consented, !routing.mustShowForceUpdate, sceneActive,
              ApiClient.supportsCarrierLogin else { return nil }
        let routeID = top.id
        let owner = network.ownershipNow()
        return routing.privacy.carrierLogin.session(route: routeID) { [weak self] in
            guard let self, sceneActive, !routing.mustShowForceUpdate, routing.privacy.routerPrivacy == .consented,
                  routing.router.path.last?.route == RoutePolicy.login, routing.router.path.last?.id == routeID
            else { return false }
            return network.ownershipNow() == owner
        }
    }
}

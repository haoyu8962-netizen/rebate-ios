import Combine
import CouliNetwork
import Foundation
import ProductSearch
import Router
import Trade

/// 页面状态只关联原位置和点击标记。恢复栈中不解析商品链接，也不以新搜索结果替换原点击。
@MainActor
final class SearchPurchaseRestoration {
    private var sources: [UUID: @MainActor () -> LoginPurchaseMark?] = [:]
    struct Scope: Equatable, Codable {
        let environment: String
        /// 与搜索历史同源的本次登录标识，不能用于认证。不保存账号、令牌、手机号或登录资料。
        let epoch: String?
    }

    struct Snapshot: Equatable, Codable {
        let mark: LoginPurchaseMark
        let scope: Scope
    }

    private var scope: (@MainActor () -> Scope?)?
    private weak var router: Router?
    private var waiting: (id: UUID, snapshot: Snapshot)?
    private var watching: UUID?
    private var status: SearchObservation?
    private var updateChange: AnyCancellable?

    func attach(client: ApiClient, routing: AppRouting, readable: @escaping @MainActor () -> Bool) {
        router = routing.router
        scope = { [weak routing, weak client] in
            guard let routing, let client, routing.environment.gate == .settled, !routing.environment.switching,
                  routing.privacy.state.decision == .consented, readable() else { return nil }
            let identity = client.currentIdentity(credentialsReadable: true)
            guard identity.identityKnown, !identity.member || identity.loginEpoch?.isEmpty == false else { return nil }
            return Scope(
                environment: routing.environment.current.id,
                epoch: identity.member ? identity.loginEpoch : nil
            )
        }
    }

    /// 游客可在恢复前完成登录。已登录后又被系统回收时，只能由同一次会话继续。
    private func checked(_ snapshot: Snapshot) -> Snapshot? {
        guard let current = scope?() else { return nil }
        guard snapshot.scope.environment == current.environment,
              snapshot.scope.epoch == nil || snapshot.scope.epoch == current.epoch else {
            if let router {
                snapshot.mark.discardIfCurrent(in: RouterPurchasePending(router: router))
            }
            return nil
        }
        return Snapshot(mark: snapshot.mark, scope: current)
    }

    func restore(_ snapshot: Snapshot, on destination: RouteDestination) {
        guard !destination.readonly, !destination.fromForceUpdatePage, let valid = checked(snapshot) else { return }
        waiting = (destination.id, valid)
    }

    /// 只接完整恢复的栈顶来源页，允许登录页直接盖在上面。中途遇到不可恢复的页面，不能把内层点击交给同名外层页面。
    func savedMark(in path: [RouteDestination]) -> Snapshot? {
        let stack = path.dropLast(path.last?.route == PurchaseRoutes.login ? 1 : 0)
        guard let source = stack.last, !source.readonly, !source.fromForceUpdatePage,
              stack.allSatisfy({ SearchRouteRestoration.restorableRoutes.contains($0.route ?? "") }) else { return nil }
        if let waiting, waiting.id == source.id {
            return checked(waiting.snapshot)
        }
        guard let mark = sources[source.id]?(), let current = scope?() else { return nil }
        return Snapshot(mark: mark, scope: current)
    }

    func prune(_ alive: Set<UUID>) {
        sources = sources.filter { alive.contains($0.key) }
        if let waiting, !alive.contains(waiting.id) {
            self.waiting = nil
        }
        if let watching, !alive.contains(watching) {
            stopObserving()
        }
    }

    /// 在跳转来源与待跟单卡都接好后才恢复。配置、版本结果还未到位时等后续通知，登录及前台变化沿用 AppTrade。
    func bind(
        _ controller: OpenPurchaseController, destination: RouteDestination,
        config: AppConfig, update: AppUpdate, allowed: @escaping @MainActor () -> Bool
    ) {
        guard !destination.readonly, !destination.fromForceUpdatePage else { return }
        let page: LoginPurchasePage
        switch destination.route {
        case AppSearchRoutes.search: page = .search
        case AppSearchRoutes.productDetail:
            guard let platform = destination.params["platform"]?.stringValue,
                  let key = destination.params["product_key"]?.stringValue else { return }
            page = .detail(platform: platform, productKey: key)
        default: return
        }
        let id = destination.id
        sources[id] = { [weak controller] in controller?.loginPurchaseMark(for: page) }
        guard let waiting, waiting.id == id else { return }
        self.waiting = nil
        guard let valid = checked(waiting.snapshot) else { return }
        stopObserving()
        watching = id
        controller.restoreLoginPurchase(valid.mark, for: page, allowed: allowed)
        let resume: @MainActor () -> Void = { [weak self, weak controller] in
            guard self?.watching == id else { return }
            if controller?.resumeRestoredClickIfNeeded() != true {
                self?.stopObserving()
            }
        }
        status = config.observeSearchConfig(resume)
        updateChange = update.$ui.dropFirst().receive(on: DispatchQueue.main).sink { _ in
            MainActor.assumeIsolated { resume() }
        }
        Task { @MainActor in resume() }
    }

    private func stopObserving() {
        watching = nil
        status?.cancel()
        status = nil
        updateChange = nil
    }
}

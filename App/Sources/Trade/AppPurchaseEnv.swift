import Combine
import CouliNetwork
import Foundation
import ProductSearch
import Router
import Trade

/// 一个发起页的购买环境（PurchaseEnv）。
@MainActor
final class AppPurchaseEnv: PurchaseEnv {
    private weak var trade: AppTrade?
    private let update: @MainActor (TradeObject, @escaping (TradeObject) -> TradeObject) -> Void
    /// 购买派生的补齐：目标卡、尝试的固定归属（r3f NEW-03）、合并。
    typealias Refetch = @MainActor (
        TradeObject, RequestOwnership?, @escaping (TradeObject, TradeObject) -> TradeObject
    ) -> Void
    private let refetch: Refetch
    /// 执行器（弱引用即可；只为调试时能从环境找到它）。
    private(set) weak var retain: OpenPurchaseController?
    private var updateChange: AnyCancellable?
    private var pageReturn: AnyCancellable?
    private var consentFailure: AnyCancellable?

    func attach(_ controller: OpenPurchaseController, routing: AppRouting, sourceID: UUID) {
        retain = controller
        controller.loginPurchasePermission = { [weak routing] in
            switch routing?.pendingUpdate {
            case .ok, .belowRecommended:
                guard let router = routing?.router else { return .discard }
                return (router.path.last?.id ?? router.tabRoot.id) == sourceID ? .allowed : .waiting
            case .checking: return .waiting
            case .belowMin, .unknown, nil: return .discard
            }
        }
        pageReturn = routing.router.$path.dropFirst().sink { [weak controller, weak routing] path in
            MainActor.assumeIsolated {
                guard let controller, let routing else { return }
                Self.checkSource(controller, path: path, routing: routing, id: sourceID)
            }
        }
        consentFailure = routing.failedConsent.sink { [weak controller] in
            MainActor.assumeIsolated { controller?.abandonConsentPurchase() }
        }
        updateChange = routing.pendingUpdateChanges.removeDuplicates().sink { [weak controller] _ in
            MainActor.assumeIsolated { controller?.loginPurchaseUpdateChanged() }
        }
    }

    /// 普通后台不会改变导航栈。用户主动打开其他内容时，即便原页仍留在栈里也同步取消旧购买。
    private static func checkSource(
        _ controller: OpenPurchaseController, path: [RouteDestination], routing: AppRouting, id: UUID
    ) {
        let root = routing.router.tabRoot.id
        if (path.last?.id ?? root) == id {
            // @Published 先发通知再写入路径。等栈顶真正回到原页再核对，进店也用同一份路径。
            Task { @MainActor [weak controller] in controller?.loginPurchaseUpdateChanged() }
            return
        }
        let agreement = path.last?.route == "Agreement"
        let stack = path.dropLast(agreement ? 1 : 0)
        let login = stack.last?.route == PurchaseRoutes.login && (stack.dropLast().last?.id ?? root) == id
        let fromConsent = agreement && routing.privacy.isPrompting && (stack.last?.id ?? root) == id
        controller.purchaseSourceCovered(byLogin: login, byConsentAgreement: fromConsent)
    }

    init(
        trade: AppTrade,
        updateCard: @escaping @MainActor (TradeObject, @escaping (TradeObject) -> TradeObject) -> Void,
        refetchCard: @escaping Refetch
    ) {
        self.trade = trade
        update = updateCard
        refetch = refetchCard
    }

    func loggedIn() -> Bool {
        trade?.loggedIn ?? false
    }

    func basicMode() -> Bool {
        trade?.basicMode ?? true
    }

    func requestConsent() {
        trade?.requestConsent()
    }

    func platformStatus(_ platform: String) -> String? {
        trade?.platformStatus(platform)
    }

    func markPlatformStatus(_ platform: String, status: String) {
        trade?.overrides.mark(platform, status: status)
    }

    func updateCard(_ target: TradeObject, transform: @escaping (TradeObject) -> TradeObject) {
        update(target, transform)
    }

    func open(route: String, params: [String: String]) {
        trade?.open(route: route, params: params)
    }

    func refetchCard(
        _ target: TradeObject, request: RequestOwnership?, merge: @escaping (TradeObject, TradeObject) -> TradeObject
    ) {
        refetch(target, request, merge)
    }

    func helpLink(_ key: String) -> (route: String, params: [String: String])? {
        trade?.helpLink(key)
    }
}

extension AppTrade {
    /// 固定的请求归属仍是当前的：只比内存里的会话世代与作废世代，不读令牌（同 `authManagePage` 的 stillOwned，D10-4007）。
    /// AppOrders 换掉 `jumpOrigin` / `jumpSource` 时不动它。
    static func requestCurrent(_ client: ApiClient) -> @MainActor (RequestOwnership) -> Bool {
        { client.sessionGeneration == $0.generation && client.invalidationTicket == $0.epoch }
    }
}

/// 购买待办（BR-ID-10）：Router 的同一份本地记录（只存 1 条、10 分钟、完成一步重新计时、退出登录 / 切换环境清除），动作名 open_link。
@MainActor
final class RouterPurchasePending: PurchasePending {
    private let router: Router

    init(router: Router) {
        self.router = router
    }

    @discardableResult
    func register(_ params: TradeObject) -> Bool {
        router.registerAction(PurchasePendingKeys.action, params: params)
    }

    func peek() -> TradeObject? {
        router.pendingAction(PurchasePendingKeys.action)
    }

    var held: Bool {
        router.pendingHeld
    }

    func stepDone() {
        router.markActionStepDone(PurchasePendingKeys.action)
    }

    func clear() {
        router.clearAction(PurchasePendingKeys.action)
    }
}

extension AppTrade {
    /// 由请求归属组成的来源键（只比较）。
    func ownershipKey(_ request: RequestOwnership?) -> String? {
        request.map { "\($0.account ?? "-")#\($0.generation)#\($0.epoch)" }
    }

    func bindProducts(_ controller: OpenPurchaseController, stopped: (@MainActor (ProductStop, TradeObject) -> Void)?) {
        controller.canStartPurchase = { [weak self] in self?.transactionBusy == false }
        controller.productCurrent = { [weak products] item in
            products?.stop(item) == nil && ProductStop.initialReason(item) == nil
        }
        controller.onProductStop = { [weak products] item, code in
            guard let products, let reason = ProductStop.Reason(rawValue: code),
                  let state = ProductStop(item: item, reason: reason, duringPurchase: true) else { return }
            // 详情订阅会话，只有列表另外传入提示回调。即使没有回调，也必须先写入停购结论。
            let recorded = products.record(state)
            stopped?(recorded, item)
        }
        controller.onRecheck = { [weak products] product in products?.reprice(product) }
    }
}

/// 网页授权的待办只存于本容器，既不覆盖原生待办，也不参加重启恢复。
/// 调度器只弱引用活跃的记录，在同一次版本检查的五秒截止点通知网页结束等待。
@MainActor
final class WebPurchasePending: PurchasePending {
    private let record = MemoryPurchasePending()
    private weak var routing: AppRouting?

    init(routing: AppRouting) {
        self.routing = routing
    }

    @discardableResult
    func register(_ params: TradeObject) -> Bool {
        guard record.register(params) else { return false }
        routing?.webPurchases.add(self)
        routing?.scheduleLaunchRetry()
        return true
    }

    func peek() -> TradeObject? {
        record.peek()
    }

    func stepDone() {
        record.stepDone()
    }

    func clear() {
        record.clear()
        routing?.webPurchases.remove(self)
        routing?.scheduleLaunchRetry()
    }
}

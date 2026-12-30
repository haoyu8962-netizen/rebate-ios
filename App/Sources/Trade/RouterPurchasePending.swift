import Router
import Trade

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

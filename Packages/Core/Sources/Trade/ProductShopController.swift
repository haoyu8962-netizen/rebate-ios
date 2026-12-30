import Combine
import CouliNetwork
import Foundation
import Generated

public enum ProductShopDialog: Equatable, Sendable {
    case authorize(Int)
    case retry
    case contact
    case browser
}

/// 弹层和加载层的票据只交给本次渲染的按钮。没有无返利购买或下单须知的状态。
public struct ProductShopState: Equatable, Sendable {
    public internal(set) var busy = false
    public internal(set) var dialog: ProductShopDialog?
    public internal(set) var ticket: UUID?
    public internal(set) var platform = ""
    public internal(set) var toast: PurchaseToast?
    public internal(set) var rateLimited = false
    public internal(set) var messageKey: String?
    public internal(set) var traceId: String?
    public internal(set) var rechecking = false

    public var blocksPurchase: Bool {
        busy || dialog != nil
    }
}

/// 详情每页一份。借用本页购买的身份、授权、跳转及限流能力，进店请求、票据和取消范围始终独立。
@MainActor
public final class ProductShopController: ObservableObject {
    static let unavailable = "error.30146"
    let purchase: OpenPurchaseController
    private let currentProduct: @MainActor () -> TradeObject?
    let visible: @MainActor () -> Bool
    let group = "shop." + UUID().uuidString
    private var gateObservation: AnyCancellable?
    private var toastID = 0
    private var left = false
    private(set) var foreground = true
    var attempt: ShopAttempt?
    var authFlow: TaobaoAuthFlow?
    var work: Task<Void, Never>?

    @Published public internal(set) var state = ProductShopState()

    /// 有全局账号级停用状态及统一客服时由页面注入，服务端 30153 始终优先。
    public var isBlocked: (@MainActor (String) -> Bool)?
    public var onBlocked: (@MainActor (String) -> Void)?
    public var onContact: (@MainActor () -> Void)?

    public init(
        purchase: OpenPurchaseController, currentProduct: @escaping @MainActor () -> TradeObject?,
        visible: @escaping @MainActor () -> Bool
    ) {
        self.purchase = purchase
        self.currentProduct = currentProduct
        self.visible = visible
        gateObservation = purchase.$state.map(\.rateLimited).removeDuplicates().sink { [weak self] limited in
            self?.state.rateLimited = limited
        }
    }

    /// 入口是否显示。是否可点另查前后台、遮罩、购买互斥和限流。
    public var available: Bool {
        !left && !purchase.isLeft && target != nil
    }

    public var canTap: Bool {
        available && canPurchase && purchaseIdle && !purchase.pending.held
    }

    public var canPurchase: Bool {
        !state.blocksPurchase && purchase.canTap && pageActive
    }

    private var pageActive: Bool {
        !left && foreground && purchase.foreground && !purchase.isLeft && visible()
    }

    private var purchaseIdle: Bool {
        // 取消或放弃超时后，旧请求仍可更新卡片，但已丧失外跳许可。只拦仍有效的购买流程。
        guard !purchase.busy, purchase.state.phase == .idle, purchase.authResume == nil,
              !purchase.awaitingAuthReturn, purchase.authFlow == nil,
              purchase.calls.count(group: OpenPurchaseController.authGroup) == 0 else { return false }
        if let ready = purchase.ready, purchase.permitted(ready.attempt) {
            return false
        }
        // 关闭购买的授权未完成提示后，旧 context 可能保留，但其待办已清。不要据此永远禁用进店。
        guard let auth = purchase.authContext else { return true }
        return purchase.ownPending(auth.attempt, kind: PurchasePendingKeys.kindAuth) == nil
    }

    private var target: ShopTarget? {
        guard let card = currentProduct(), purchase.purchasable(card, notify: false) else { return nil }
        return ShopTarget(card)
    }

    /// 只从详情点击进入。登录、隐私同意不登记购买待办，回到本页由用户再点。
    public func open() {
        guard canTap, let target else { return }
        if purchase.env.basicMode() {
            purchase.env.requestConsent()
            return
        }
        guard purchase.env.loggedIn() else {
            purchase.env.open(route: PurchaseRoutes.login, params: [:])
            return
        }
        let source = purchase.captureSource()
        guard let request = source.request, request.pinsAccount, let account = request.account, !account.isEmpty,
              let origin = source.origin, !origin.isEmpty else {
            toast(Self.unavailable)
            return
        }
        let current = ShopAttempt(target: target, request: request, origin: origin, click: purchase.click)
        attempt = current
        state.platform = target.platform
        state.toast = nil
        guard validate(current) else { return }
        send(current)
    }

    /// 跳转、授权及异步回调都只比较原商品与原账号。相同平台的另一件商品也不能接收旧结果。
    private func ownsContext(_ current: ShopAttempt) -> Bool {
        attempt === current && !left && !purchase.isLeft && purchase.click == current.click && purchaseIdle
            && !purchase.pending.held && purchase.env.loggedIn() && !purchase.env.basicMode()
            && purchase.requestCurrent?(current.request) == true && purchase.originCurrent(current.origin)
            && !current.expired
    }

    func owns(_ current: ShopAttempt) -> Bool {
        ownsContext(current) && target == current.target
    }

    func live(_ current: ShopAttempt) -> Bool {
        pageActive && owns(current)
    }

    /// 已经唤起外部授权后允许应用留在后台，重新取得前台后才会继续流程。
    func validate(_ current: ShopAttempt, duringAuthorization: Bool = false) -> Bool {
        guard attempt === current else { return false }
        guard duringAuthorization || pageActive, ownsContext(current) else {
            finish()
            return false
        }
        guard target == current.target else {
            // 旧购买复核使原商品的进店资格失效。只在原页提示，换商品、换号或离开后保持静默。
            if let card = currentProduct(), TJSON.string(card["rebate_basis"]) == "no_rebate",
               TJSON.string(card["platform"]) == current.target.platform,
               TJSON.string(card["product_key"]) == current.target.productKey {
                if pageActive {
                    toast(Self.unavailable)
                } else if duringAuthorization, !foreground, current.backgrounded {
                    // 后台不显示提示，也不保存可继续进店的结果。回前台重新校验身份、页面和报价。
                    current.quoteChanged = true
                } else {
                    finish()
                }
            } else {
                finish()
            }
            return false
        }
        return true
    }

    func present(_ dialog: ProductShopDialog?, busy: Bool = false, key: String? = nil, traceId: String? = nil) {
        var next = state
        next.ticket = UUID()
        next.dialog = dialog
        next.busy = busy
        next.messageKey = key
        next.traceId = traceId
        next.rechecking = attempt?.recheck == true
        state = next
    }

    func finish() {
        attempt = nil
        work?.cancel()
        work = nil
        authFlow?.cancelSession()
        authFlow = nil
        purchase.calls.cancel(group: group)
        var next = ProductShopState()
        next.platform = state.platform
        next.rateLimited = state.rateLimited
        state = next
    }

    func toast(_ key: String, traceId: String? = nil) {
        finish()
        toastID &+= 1
        state.toast = PurchaseToast(key: key, traceId: traceId, id: toastID)
    }

    public func consumeToast() {
        guard state.toast != nil else { return }
        state.toast = nil
    }

    public func dismiss(_ ticket: UUID?) {
        guard let ticket, ticket == state.ticket, let current = attempt else { return }
        if case .authorize = state.dialog {
            guard !state.busy, validate(current) else { return }
            retryOnly(current)
        } else {
            finish()
        }
    }

    public func contactService(_ ticket: UUID?) {
        guard let ticket, ticket == state.ticket, state.dialog == .contact, let current = attempt,
              validate(current) else { return }
        finish()
        if let onContact {
            onContact()
        } else {
            purchase.env.open(route: PurchaseRoutes.help, params: [:])
        }
    }

    public func sessionChanged() {
        guard let current = attempt else {
            consumeToast()
            return
        }
        if !owns(current) {
            finish()
        }
    }

    public func leave() {
        left = true
        gateObservation = nil
        finish()
    }

    /// 被反馈或其他页覆盖时连同等待中的授权一起作废；按钮回调必须改用有票据的 dismiss。
    public func cancel() {
        guard attempt != nil || state.toast != nil else { return }
        finish()
    }

    /// 外部授权是唯一允许跨前后台等待的步骤。普通请求或浏览器提示中断即作废，绝不自动继续外跳。
    public func setForeground(_ active: Bool) {
        guard !left, foreground != active else { return }
        foreground = active
        guard let current = attempt else {
            if !active {
                consumeToast()
            }
            return
        }
        if active {
            guard validate(current) else { return }
            // 返利在回来前已恢复，原授权流程仍已失效。解除忙碌态，等用户主动再点。
            guard !current.quoteChanged else { return finish() }
            resumeAuthorization(current)
        } else if current.externalAuth {
            current.backgrounded = true
        } else {
            finish()
        }
    }
}

struct ShopTarget: Equatable {
    let platform: String
    let productKey: String
    let itemRef: String?
    let shopName: String

    init?(_ card: TradeObject) {
        guard TJSON.flag(card["shop_entry"]), TJSON.string(card["rebate_basis"]) != "no_rebate",
              let platform = TJSON.string(card["platform"]),
              Platform.allCases.contains(where: { $0.rawValue == platform }),
              let name = TJSON.string(card["shop_name"]), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let key = TJSON.string(card["product_key"]), !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        self.platform = platform
        productKey = key
        shopName = name
        let ref = TJSON.string(card["item_ref"])
        itemRef = ref?.isEmpty == false ? ref : nil
    }
}

@MainActor
final class ShopAttempt {
    let target: ShopTarget
    let request: RequestOwnership
    let origin: String
    let click: Int
    private let start = ContinuousClock.now
    var authData: TradeObject?
    var recheck = false
    var externalAuth = false
    var backgrounded = false
    var quoteChanged = false
    var returned: ShopAuthorizationReturn?

    var expired: Bool {
        start.duration(to: .now) > .milliseconds(MemoryPurchasePending.ttlMillis)
    }

    init(target: ShopTarget, request: RequestOwnership, origin: String, click: Int) {
        self.target = target
        self.request = request
        self.origin = origin
        self.click = click
    }
}

enum ShopAuthorizationReturn {
    case query
    case taobao(TaobaoAuthOutcome)
}

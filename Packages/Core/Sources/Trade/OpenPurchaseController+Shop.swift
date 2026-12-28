import CouliNetwork
import Foundation

/// BR-PRICE-21。共用登录、授权计数、超时和前台许可，店铺没有购买 link、价格确认、下单须知或跟单。
extension OpenPurchaseController {
    public var enteringShop: Bool {
        current?.shop != nil
    }

    public var requiresAttributedJump: Bool {
        enteringShop || isPageConversion
    }

    public func enterShop(_ shop: ProductShop.Entry) {
        guard canStartPurchase?() != false, !transactionBusy else { return }
        enterShop(shop, userAuthRetry: false, source: nil)
    }

    func enterShop(_ shop: ProductShop.Entry, userAuthRetry: Bool, source: JumpSource?) {
        guard validShop(shop), !busy, !gate.active, conversion == nil else { return }
        abandonLoginPurchase()
        spm = nil
        startClick(shop.card, key: keys.start(), noRebate: false, noRebateReason: nil,
                   userAuthRetry: userAuthRetry, source: source, shop: shop)
    }

    func validShop(_ shop: ProductShop.Entry) -> Bool {
        !left && foreground && !env.basicMode() && shopCurrent?(shop) == true && purchasable(shop.card, notify: false)
    }

    func shopRequestAllowed(_ attempt: PurchaseAttempt) -> Bool {
        guard let shop = attempt.shop else { return true }
        guard validShop(shop) else {
            revokePermit()
            state.phase = .idle
            return false
        }
        guard env.loggedIn() else {
            state.phase = .idle
            requireLogin(attempt)
            return false
        }
        return true
    }

    // 点击后排到主线程再发送，期间账号、在栈页面或商品状态都可能变化。
    func queuedRequestAllowed(_ attempt: PurchaseAttempt, origin: String?) -> Bool {
        // 原生购买排队期间也可能在别处确认该商品已下架。转链页不绑定商品会话。
        let allowed = attempt.shop == nil || (permitted(attempt) && originCurrent(origin))
        guard allowed, mayExecute(attempt) else {
            timer?.cancel()
            revokePermit()
            if state.phase == .loading {
                state.phase = .idle
            }
            return false
        }
        return true
    }

    func mayExecute(_ attempt: PurchaseAttempt) -> Bool {
        guard let shop = attempt.shop else { return productCurrent?(attempt.card) != false }
        return env.loggedIn() && validShop(shop)
    }

    func shopSuccess(_ data: TradeObject, attempt: PurchaseAttempt, origin: String?, request: RequestOwnership?) {
        guard mayExecute(attempt) else { return }
        guard let jump = TJSON.object(data["jump"]),
              ShopPlan.valid(jump, platform: attempt.platform), !executor.expired(jump) else {
            toast("error.30146")
            return
        }
        execute(ReadyJump(plan: jump, identity: nil, attempt: attempt, origin: origin, request: request))
    }

    func handledShopError(_ code: Int, attempt: PurchaseAttempt, trace: String?) -> Bool {
        guard attempt.shop != nil else { return false }
        switch code {
        case 10001, 30101, 30102, 30111, 50301, 42901, 10405:
            return false
        case 30153:
            showDialog(.notice(textKey: "error.30153", traceId: nil, noRebate: false, contact: true, retry: false),
                       from: attempt)
        default:
            toast("error.30146", traceId: code >= 50000 ? trace : nil)
        }
        return true
    }

    func shopJumpFinished(_ outcome: JumpOutcome) {
        if outcome.cancelled || outcome.stopped {
            return
        }
        if outcome.expired {
            toast(PurchaseTextKeys.jumpExpired)
            return
        }
        switch outcome.run.final {
        case JumpTypes.finalOpened, JumpTypes.finalBrowser: break
        case JumpTypes.finalCopied, JumpTypes.finalNotInstalled:
            toast(PurchaseTextKeys.copied)
        default: toast("error.30146")
        }
    }
}

/// 只接受接口返回的各步原值，不补普通店铺网址。
enum ShopPlan {
    static func valid(_ plan: TradeObject, platform: String) -> Bool {
        guard let primary = TJSON.object(plan["primary"]), let other = plan["fallbacks"] as? [TradeObject]
        else { return false }
        return ([primary] + other).allSatisfy { step in
            guard let type = TJSON.string(step["type"]), let value = TJSON.string(step["value"]), !value.isEmpty
            else { return false }
            switch type {
            case JumpTypes.universalLink, JumpTypes.h5:
                guard let url = URL(string: value) else { return false }
                return url.scheme?.lowercased() == "https" && url.host?.isEmpty == false &&
                    url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
            case JumpTypes.scheme:
                let allowed = ["taobao": ["taobao", "tbopen"], "jd": ["openapp.jdmobile"],
                               "pdd": ["pinduoduo"]]
                guard let scheme = URL(string: value)?.scheme?.lowercased() else { return false }
                return allowed[platform]?.contains(scheme) == true
            case JumpTypes.sdk, JumpTypes.copyTpwd: return platform == "taobao"
            default: return false
            }
        }
    }
}

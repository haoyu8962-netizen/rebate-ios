import CouliNetwork
import Foundation

extension OpenPurchaseController {
    /// 场景保存时再核对页面与尝试，不能让另一个页面碰巧买了同一件商品就接走这次操作。
    public func loginPurchaseMark(for page: LoginPurchasePage) -> LoginPurchaseMark? {
        guard !left, current != nil || loginRecovery != nil, !pending.held, let record = pending.peek() else {
            return nil
        }
        if let recovery = loginRecovery, current == nil {
            guard recovery.page == page, recovery.attempt(record: record) != nil else { return nil }
            return recovery.mark
        }
        guard let attempt = current, let owner = UUID(uuidString: pageToken),
              ownPending(attempt, kind: PurchasePendingKeys.kindLogin) != nil else { return nil }
        let mark = LoginPurchaseMark(owner: owner, click: attempt.click)
        let recovery = LoginPurchaseRecovery(mark: mark, page: page, allowed: { false })
        guard let original = recovery.attempt(record: record),
              original.linkId == attempt.linkId, original.key == attempt.key, original.body == attempt.body,
              original.platform == attempt.platform,
              original.card["product_key"] as? String == attempt.card["product_key"] as? String else { return nil }
        return mark
    }

    /// 只在栈恢复创建的全新执行器上安装，不沿用旧请求的归属或授权。仍需等会话与页面条件都满足。
    public func restoreLoginPurchase(
        _ mark: LoginPurchaseMark, for page: LoginPurchasePage, allowed: @escaping @MainActor () -> Bool
    ) {
        guard !left, click == 0, current == nil, loginRecovery == nil, consentCard == nil else { return }
        loginRecovery = LoginPurchaseRecovery(mark: mark, page: page, allowed: allowed)
        bindLoginRecoverySession()
    }

    /// 冷启动已经登录，或重启后首次完成登录时固定这一份请求归属。待版本、配置、登录引导期间换号也不能接走旧点击。
    func bindLoginRecoverySession() {
        guard let recovery = loginRecovery else { return }
        if let source = recovery.signedSource {
            guard let fixed = source.request, requestCurrent?(fixed) == true, originCurrent(source.origin) else {
                cancelLoginRecovery()
                return
            }
        } else if !env.basicMode(), env.loggedIn() {
            loginRecovery?.signedSource = captureSource()
        }
    }

    /// 只有从持久化恢复的这次点击才接收配置就绪通知。避免让旧的监听器重放用户后来的其他操作。
    public func resumeRestoredClickIfNeeded() -> Bool {
        guard loginRecovery != nil else { return false }
        resumeAfterLogin()
        return loginRecovery != nil
    }

    /// 主线程同步复核和消费。之后沿用原有发送、改价确认、授权、超时重试和外跳逻辑。
    func resumeRestoredLogin() {
        bindLoginRecoverySession()
        guard let recovery = loginRecovery, current == nil, click == 0, canTap, !transactionBusy,
              conversion == nil, !enteringShop, consentCard == nil, !env.basicMode(),
              recovery.allowed(), canStartPurchase?() != false else { return }
        guard let record = pending.peek(), let original = recovery.attempt(record: record) else {
            loginRecovery = nil
            return
        }
        guard env.platformStatus(original.platform) == "on", purchasable(original.card, notify: false) else { return }
        guard let source = recovery.signedSource, let fixed = source.request,
              fixed.account?.isEmpty == false, requestCurrent?(fixed) == true,
              source.origin != nil, originCurrent(source.origin),
              !left, foreground, !pending.held, env.loggedIn(), !env.basicMode(), recovery.allowed(),
              current == nil, let latest = pending.peek(), recovery.mark.matches(latest),
              TJSON.encode(record) == TJSON.encode(latest) else { return }
        loginRecovery = nil
        pending.clear()
        keys.restoreLoginKey(original.key)
        card = original.card
        spm = recovery.page.spm
        state.platform = original.platform
        state.card = original.card
        replayLogin(original, source: source)
    }

    func replayLogin(_ attempt: PurchaseAttempt, source: JumpSource? = nil) {
        click += 1
        let replay = attempt.replay(click: click)
        replay.source = source
        current = replay
        ready = nil
        grantPermit(replay)
        send(replay)
    }

    /// 登录成功时先保存会话再关页面。未登录就返回代表放弃，不得等下次登录再外跳。
    public func restoredLoginDismissed() {
        guard loginRecovery != nil, !env.loggedIn() else { return }
        cancelLoginRecovery()
    }

    /// 页面离开或主动重新点击只结束本页恢复资格，不清除别的页面刚登记的操作。
    func cancelLoginRecovery() {
        guard let recovery = loginRecovery else { return }
        loginRecovery = nil
        if !pending.held, let record = pending.peek(), recovery.attempt(record: record) != nil {
            pending.clear()
        }
    }
}

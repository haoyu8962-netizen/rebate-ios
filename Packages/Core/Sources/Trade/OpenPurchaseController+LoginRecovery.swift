import CouliNetwork
import Foundation

public extension OpenPurchaseController {
    /// 场景保存时再核对页面与尝试，不能让另一个页面碰巧买了同一件商品就接走这次操作。
    func loginPurchaseMark(for page: LoginPurchasePage) -> LoginPurchaseMark? {
        guard !left else { return nil }
        bindLoginRecoverySession()
        // 登录已完成但资料查询暂缓时，只保存标记。实际消费仍须等待解除暂缓或同次登录的安全恢复。
        guard current != nil || loginRecovery != nil, !pending.held || env.loggedIn(),
              let record = pending.peek() else {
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
    func restoreLoginPurchase(
        _ mark: LoginPurchaseMark, for page: LoginPurchasePage, allowed: @escaping @MainActor () -> Bool
    ) {
        guard !left, click == 0, current == nil, loginRecovery == nil, consentCard == nil else { return }
        loginRecovery = LoginPurchaseRecovery(mark: mark, page: page, allowed: allowed)
        bindLoginRecoverySession()
    }

    /// 冷启动已经登录，或重启后首次完成登录时固定这一份请求归属。待版本、配置、登录引导期间换号也不能接走旧点击。
    internal func bindLoginRecoverySession() {
        if let attempt = current, attempt.awaitingLogin {
            bindLoginOwner(attempt)
        }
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

    /// 普通登录也有等待资料、等页面返回的窗口。先固定登录归属，保存场景或重放时只作比较，不能重绑。
    private func bindLoginOwner(_ attempt: PurchaseAttempt) {
        if let source = attempt.signedLoginSource {
            guard !env.basicMode(), env.loggedIn(), let request = source.request,
                  requestCurrent?(request) == true, originCurrent(source.origin) else {
                abandonLoginPurchase()
                return
            }
        } else if !env.basicMode(), env.loggedIn(), requestCurrent != nil {
            let source = captureSource()
            guard source.origin != nil, let request = source.request, request.account?.isEmpty == false,
                  requestCurrent?(request) == true else {
                abandonLoginPurchase()
                return
            }
            attempt.signedLoginSource = source
        }
    }

    /// 版本变化可能没有带来画面更新，例如已经成功过一次后回到前台再次检查。
    func loginPurchaseUpdateChanged() {
        guard !left else { return }
        if authContext != nil || authResume != nil, loginPurchasePermission?() == .discard {
            abandonAuthorizationPurchase()
        }
        if consentGranted, loginPurchasePermission?() == .discard {
            abandonConsentPurchase()
        }
        resumeAfterLogin()
    }

    internal func mayResumeLoginPurchase() -> Bool {
        switch loginPurchasePermission?() ?? .allowed {
        case .allowed: return true
        case .waiting: return false
        case .discard:
            abandonLoginPurchase()
            return false
        }
    }

    /// 只有从持久化恢复的这次点击才接收配置就绪通知。避免让旧的监听器重放用户后来的其他操作。
    func resumeRestoredClickIfNeeded() -> Bool {
        guard loginRecovery != nil else { return false }
        resumeAfterLogin()
        return loginRecovery != nil
    }

    /// 主线程同步复核和消费。之后沿用原有发送、改价确认、授权、超时重试和外跳逻辑。
    internal func resumeRestoredLogin() {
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

    internal func replayLogin(_ attempt: PurchaseAttempt, source: JumpSource? = nil) {
        click += 1
        let replay = attempt.replay(click: click)
        replay.source = source
        current = replay
        ready = nil
        grantPermit(replay)
        send(replay)
    }

    /// 登录成功时先保存会话再关页面。未登录就返回代表放弃，不得等下次登录再外跳。
    func restoredLoginDismissed() {
        guard loginRecovery != nil, !env.loggedIn() else { return }
        cancelLoginRecovery()
    }

    /// 用户改点商品或进店时，暂缓中的旧购买也必须作废；不释放登录引导，也不动其他页面或其后的尝试。
    func abandonLoginPurchase() {
        abandonAuthorizationPurchase()
        abandonConsentPurchase()
        cancelLoginRecovery()
        if let current, current.awaitingLogin {
            current.awaitingLogin = false
            current.signedLoginSource = nil
            clearOwnPending(current, kind: PurchasePendingKeys.kindLogin)
        }
    }

    internal func cancelLoginRecovery() {
        guard let recovery = loginRecovery else { return }
        loginRecovery = nil
        if let record = pending.peek(), recovery.attempt(record: record) != nil {
            pending.clear()
        }
    }
}

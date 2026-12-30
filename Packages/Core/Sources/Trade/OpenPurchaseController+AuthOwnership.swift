import CouliNetwork
import Foundation

// MARK: - 授权归属与固定来源

extension OpenPurchaseController {
    /// 授权归属仍有效（共性第 20 条）：页面没离开、世代没变、授权上下文仍是它、购买尝试仍是当前的。
    func authLive(_ context: AuthContext, _ gen: Int) -> Bool {
        !left && gen == authGen && authContext === context && current === context.attempt
    }

    /// 授权归属仍有效且来源仍是拿到授权码时固定的那一份（iOS RC-06）：来源变了就作废这次授权（`dropStaleAuth`）。
    func authCurrent(_ context: AuthContext, _ gen: Int) -> Bool {
        guard authLive(context, gen), !context.purchaseAbandoned else { return false }
        guard originCurrent(context.origin) else {
            dropStaleAuth(context)
            return false
        }
        return true
    }

    /// 授权上下文的来源已不是当前（换账号、切环境、换执行器；iOS RC-06）：世代加 1 作废在途授权，收掉本页的授权会话，删本页这次尝试的待办，关弹层，
    /// 提示重新点购买取新方案；不发任何授权请求、不自动 open。
    func dropStaleAuth(_ context: AuthContext) {
        conversion?.finish(.failed)
        authGen += 1
        authFlow?.cancelSession()
        if authContext === context {
            authContext = nil
        }
        if authResume === context {
            authResume = nil
        }
        awaitingAuthReturn = false
        calls.cancel(group: context.group)
        clearOwnPending(context.attempt)
        hideDialog()
        ready = nil
        revokePermit()
        if !context.purchaseAbandoned {
            toast(PurchaseTextKeys.jumpExpired)
        }
    }

    /// 授权流程的绑定与 30104 恢复取授权地址都带授权上下文固定的请求归属（第五次修复 RC-06 残余）：alive 检查之后才换号的，网络层零发送。
    func taobaoFlow(_ context: AuthContext, _ gen: Int) -> TaobaoAuthFlow {
        TaobaoAuthFlow(
            calls: calls, group: context.group, webCode: webCode, baichuan: baichuan, keyGenerator: keyGenerator,
            expected: context.request,
            alive: { [weak self] in
                self.map { $0.authLive(context, gen) && $0.originCurrent(context.origin) } ?? false
            },
            installed: { [weak self] in self?.ports.installed($0) ?? TradeConstants.installedUnknown },
            launchAllowed: { [weak self] in self.map { $0.authPermit && $0.foreground } ?? false },
            relaunchAllowed: { [weak self] in self.map { $0.authPermit && $0.foreground } ?? false },
            mayRefresh: { !context.purchaseAbandoned }
        )
    }

    /// 授权没有结果但不是授权失败：AuthSheet 还在 busy 就回到可点，待办保留，不提示、不自动补拉。两种来路：首次拉起前被拦（进过后台 /
    /// 不在前台；D10-3931 ②）；流程按 `.abandoned` 结束、但已过 `authCurrent`（来源瞬时读失败又恢复；D10-4009），否则弹层停在 busy。
    func launchBlocked(_ context: AuthContext) {
        guard state.dialog == .authSheet(platform: context.platform, busy: true) else { return }
        state.dialog = .authSheet(platform: context.platform, busy: false)
    }

    /// 会话变化 / 切换环境（持有者通知，D10-3931 ③）：只在本页淘宝授权会话挂着、而授权上下文的归属已不是当前时作废这次授权
    /// （`dropStaleAuth`，与会话返回后才核对是同一处置，只是提前）；其余情形（没有授权、bindings 在途、归属没变）什么都不做。
    public func sessionChanged() {
        bindLoginRecoverySession()
        if let conversion, !originCurrent(conversion.source.origin) {
            conversion.finish(.failed)
            leave()
            return
        }
        guard !left, authFlow?.sessionOpen == true, let context = authContext, !authRequestCurrent(context)
        else { return }
        dropStaleAuth(context)
    }

    /// 授权上下文的归属仍是当前的（会话变化通知时用）：固定了请求归属且持有者接了 `requestCurrent` → 用它判（不读令牌，D10-4007）；
    /// 缺任何一样退回比较来源，不跳过。
    private func authRequestCurrent(_ context: AuthContext) -> Bool {
        guard let request = context.request, let requestCurrent else { return originCurrent(context.origin) }
        return requestCurrent(request)
    }

    /// 作废旧的授权归属（共性第 20 条）：新的 open 请求发出前调用。世代加 1（在途查询、授权流程的结果与延迟恢复一律丢弃），清掉授权
    /// 上下文、「等授权回来」，以及属于旧授权上下文的授权待办（之后不会被旧查询自动执行）；先作废归属再取消在途授权请求。
    func invalidateAuth() {
        authGen += 1
        let old = authContext
        authContext = nil
        awaitingAuthReturn = false
        deferred[.auth] = nil
        if let old {
            if !old.purchaseAbandoned || authFlow?.bindingInFlight != true {
                calls.cancel(group: old.group)
            }
            dropAuthPending(old)
        }
        if let resume = authResume {
            dropAuthPending(resume)
        }
        authResume = nil
    }
}

// MARK: - 弹窗上的重试与无返利购买（先核对弹窗的固定来源，APP-08 iOS NEW-02）

public extension OpenPurchaseController {
    /// 二选一的【重试】、50303 的【重试】：一次新的点击（新键）；二选一里的【重试】是用户主动授权，不受自动弹出次数限制（共性第 10 条）。
    /// 先核对弹窗的固定来源与尝试（APP-08 iOS NEW-02）：不一致（换账号、切环境、换执行器、已有新尝试）即作废弹窗，不清上下文、不发请求，
    /// 要求用户重新点购买；一致才清上下文，按产生弹窗的那次尝试的卡与固定来源发起新尝试。
    /// `ticket`：页面渲染时捕获的弹窗票据（r3f NEW-02）。票据不是当前弹窗（旧回调）时什么都不做、不碰新弹窗；是当前弹窗但来源 / 尝试
    /// 已变时作废它。
    func retryPurchase(_ ticket: PurchaseDialogTicket?) {
        defer { endConversionIfIdle() }
        let dialog = state.dialog
        let owned: DialogOrigin
        switch checkDialog(ticket) {
        case .foreign:
            return
        case .stale:
            dropStaleDialog()
            return
        case let .owned(value):
            owned = value
        }
        hideDialog()
        authContext = nil
        let target = latestCard(owned.attempt)
        var userRetry = false
        if case .authDeclined = dialog {
            userRetry = true
        }
        if let shop = owned.attempt.shop {
            enterShop(shop, userAuthRetry: userRetry, source: owned.source)
        } else {
            buy(target, spm: spm, userAuthRetry: userRetry, source: owned.source)
        }
    }

    /// 【仍去购买（无返利）】：no_rebate=true 的新请求（BR-ID-18、BR-PRICE-08）。
    /// 先核对弹窗的固定来源与尝试（APP-08 iOS NEW-02），不一致即作废弹窗（不清上下文、零请求）；原因只取自产生弹窗的同一来源。
    /// `ticket`：同 `retryPurchase(_:)`（r3f NEW-02）。
    func buyWithoutRebate(_ ticket: PurchaseDialogTicket?) {
        guard conversion == nil, !enteringShop else { return }
        let owned: DialogOrigin
        switch checkDialog(ticket) {
        case .foreign:
            return
        case .stale:
            dropStaleDialog()
            return
        case let .owned(value):
            owned = value
        }
        hideDialog()
        let reason = owned.noRebateReason
        authContext = nil
        guard !left, !busy, !gate.active else { return }
        let target = latestCard(owned.attempt)
        // 无返利购买同样先核对平台状态与可购状态（共性第 27 条；send 里还会再核对一次）
        guard purchasable(target, notify: true) else { return }
        startClick(
            target, key: keys.start(), noRebate: true, noRebateReason: reason, userAuthRetry: false,
            source: owned.source
        )
    }
}

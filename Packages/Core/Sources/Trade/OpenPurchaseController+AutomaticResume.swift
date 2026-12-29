import Foundation

extension OpenPurchaseController {
    /// 登录、补同意和授权共用同一条业务待办。释放暂缓或检查结束时，只唤醒等待中的原操作。
    func continueDeferredPurchase() {
        if consentGranted {
            resumeAfterConsent()
        }
        if authResume != nil, let resume = deferred.removeValue(forKey: .auth) {
            resume()
        }
    }

    /// 绑定已经完成，因此不再重复授权。直到版本、前台与暂缓条件全部满足才消费待办并换新键。
    func resumeAfterAuthorization(_ context: AuthContext, generation: Int, target: TradeObject) {
        guard authResume === context else { return }
        // 过期、被取消或让位给新待办后，版本复查可能不再安排唤醒，必须当场放开原入口。
        guard ownsAuthPending(context) else {
            abandonAuthorizationPurchase()
            return
        }
        guard mayResumeLoginPurchase() else {
            if authResume === context {
                waitForAuthorization(context, generation, target)
            }
            return
        }
        guard foreground, !pending.held else {
            waitForAuthorization(context, generation, target)
            return
        }
        authResume = nil
        deferred[.auth] = nil
        defer { endConversionIfIdle() }
        guard resumeStillMine(context, generation) else {
            dropAuthPending(context)
            return
        }
        guard ownsAuthPending(context) else { return }
        pending.clear()
        guard purchasable(target, notify: true) else { return }
        startClick(
            target, key: keys.resendAfterAuth(), noRebate: false, noRebateReason: nil, userAuthRetry: false,
            source: context.attempt.source, shop: context.attempt.shop
        )
    }

    private func waitForAuthorization(_ context: AuthContext, _ generation: Int, _ target: TradeObject) {
        deferred[.auth] = { [weak self] in
            self?.resumeAfterAuthorization(context, generation: generation, target: target)
        }
    }

    /// 离开发起页时终止本次自动购买。已提交给平台的绑定或查询照常结束，不再占用购买入口或改变新卡的提示。
    func abandonAuthorizationPurchase() {
        guard let context = authResume ?? authContext, !context.purchaseAbandoned else { return }
        context.purchaseAbandoned = true
        authPermit = false
        deferred[.auth] = nil
        authResume = nil
        dropAuthPending(context)
        if dialogOrigin?.attempt === context.attempt {
            hideDialog()
        }
        if current === context.attempt {
            revokePermit()
        }
        endConversionIfIdle()
    }

    public func abandonConsentPurchase() {
        guard let consent = consentCard else { return }
        consentGranted = false
        consentCard = nil
        deferred[.consent] = nil
        if let record = ownPending(kind: PurchasePendingKeys.kindConsent),
           TJSON.string(record["link_id"]) == TJSON.string(consent.card["link_id"]) {
            pending.clear()
        }
    }

    /// 路由遮盖和切后台不同。只有为当前购买展示的登录、协议可以保留原点击。
    public func purchaseSourceCovered(byLogin: Bool, byConsentAgreement: Bool) {
        if byLogin, loginRecovery != nil || current?.awaitingLogin == true {
            return
        }
        if byConsentAgreement, consentCard != nil {
            return
        }
        purchaseSourceChanged()
    }

    /// 离开发起页或更换结果来源后，原超时条和它的重试票据必须一起失效。
    public func purchaseSourceChanged() {
        cancelLoading(state.loadingTicket)
        dismissTimeout()
        abandonLoginPurchase()
    }
}

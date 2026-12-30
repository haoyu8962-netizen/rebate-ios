import CouliNetwork
import Foundation
import Generated

extension OpenPurchaseController {
    func settle(_ result: ApiResult, attempt: PurchaseAttempt, origin: String? = nil,
                request: RequestOwnership? = nil) {
        defer { endConversionIfIdle() }
        // 获取方案期间来源变了（换账号、切环境、换执行器）：旧方案作废，不更新卡片、不外跳、不弹确认（iOS RC-06）
        guard originCurrent(origin), mayExecute(attempt) else {
            ready = nil
            revokePermit()
            state.phase = .idle
            return
        }
        let late = LateResponsePolicy.decide(interrupt: interrupt == "timeout" ? LateResponsePolicy.cancel : interrupt)
        if !late.jump || !permitted(attempt) {
            // 取消、离开、后台、超时之后才到：只更新卡片（新价格、new_link_id、非零返利），不外跳、不弹确认、不进登录 / 授权
            if attempt.shop == nil, case let .success(data, _, _) = result, let object = TJSON.parse(data) {
                patchCard(attempt, Self.rechecked(object))
            }
            if state.phase == .loading {
                state.phase = .idle
            }
            return
        }
        state.phase = .idle
        switch result {
        case let .success(data, traceId, _):
            onSuccess(Self.rechecked(TJSON.parse(data) ?? [:]), traceId: traceId,
                      attempt: attempt, origin: origin, request: request)
        case let .failure(code, _, data, traceId, effect, _):
            // 非强更的 10405 按统一错误（error.50001 + trace6，F-X-09，FU-IOS-0712）；强更照旧由网络层与外壳处理
            onFailure(
                code: NonForcedUpdate.pageCode(code: code, effect: effect), data: TJSON.parse(data) ?? [:],
                traceId: traceId, effect: effect, attempt: attempt,
                origin: origin
            )
        case .transportFailure:
            // 超时、断网、没有外壳：与 8 秒超时同样处理，【重试】重放原尝试
            interrupt = "timeout"
            state.phase = .timeout
        case let .localReject(reason) where reason == LocalRejectReason.basicModeDenied:
            // 发出前隐私状态变了（撤回同意等）：按基本模式补同意
            guard attempt.shop == nil else { return }
            requestConsent(for: latestCard(attempt), spm: spm)
        default:
            toast(PurchaseTextKeys.generic)
        }
    }

    /// BR-PRICE-13 D-30：open 成功的零返利只对这笔订单有效。保留上次展示值与按钮，
    /// 不把它投给旧协议的归零确认逻辑。价格、券、库存、方案及重签的 link 仍按本次结果处理。
    /// 迟到响应走同一入口。初查无返利、不可推广（30148）都不走这里。
    static func rechecked(_ raw: TradeObject) -> TradeObject {
        guard TJSON.fen(raw["new_rebate_max_fen"]) == 0 else { return raw }
        var shown = raw
        shown.removeValue(forKey: "new_rebate_max_fen")
        shown.removeValue(forKey: "new_rebate_min_fen")
        shown.removeValue(forKey: "no_rebate_cause")
        return shown
    }

    func onSuccess(
        _ data: TradeObject, traceId: String?, attempt: PurchaseAttempt, origin: String? = nil,
        request: RequestOwnership? = nil
    ) {
        if attempt.shop != nil {
            shopSuccess(data, attempt: attempt, origin: origin, request: request)
            return
        }
        if data["availability"] as? String == Availability.offShelf.rawValue {
            stopProduct(attempt, code: 30141)
            return
        }
        // 判断基准是尝试的原卡快照：迟到响应更新过的展示卡片不能消除改价、券失效的确认（共性第 1 条，BR-PRICE-13）
        let outcome = OpenResponseAction.map(response: ["code": 0, "data": data], context: openContext(
            attempt.card, noRebateConfirmed: attempt.noRebate
        ))
        patchCard(attempt, data)
        guard let attemptId = TJSON.string(data["attempt_id"]), !attemptId.isEmpty,
              let linkId = attempt.responseLink(data, replacement: outcome.replaceLinkId), !linkId.isEmpty,
              let plan = TJSON.object(data["jump"]) else {
            // 契约必填字段缺失：保守不外跳
            toast(PurchaseTextKeys.generic, traceId: traceId)
            return
        }
        let jump = ReadyJump(
            plan: plan, identity: PurchaseIdentity(
                attemptId: attemptId,
                linkId: linkId,
                // link_jump 的账号归属固定为这次尝试的请求归属（r3g NEW-06）
                owner: request
            ),
            attempt: attempt, origin: origin, request: request
        )
        ready = jump
        if outcome.requoteNotice {
            toast(PurchaseTextKeys.requote)
        }
        switch outcome.actionRaw {
        case OpenActions.offShelf:
            // 下架：卡片原位置灰（页面按卡片状态 polite 播报），不再出「商品已下架」轻提示（APP-06v G-D07）
            ready = nil
        case OpenActions.confirmPrice, OpenActions.confirmCoupon:
            showDialog(.confirmPrice(
                oldFen: outcome.oldFinalFen, newFen: outcome.newFinalFen, rebateGone: outcome.rebateGone,
                coupon: outcome.actionRaw == OpenActions.confirmCoupon
            ))
        case OpenActions.confirmRebateGone:
            // 新旧价格都带上：价格变动未达阈值（price_changed=false）但新价不同时，弹窗不能写「价格没有变化」（共性第 45 条）
            showDialog(.confirmRebateGone(priceFen: outcome.newFinalFen, oldFen: outcome.oldFinalFen))
        case OpenActions.compareNoRebate:
            showDialog(.compareNoRebate)
        default:
            proceed(jump)
        }
    }

    func onFailure(
        code: Int, data: TradeObject, traceId: String?, effect: ErrorEffect, attempt: PurchaseAttempt,
        origin: String? = nil
    ) {
        guard !handledShopError(code, attempt: attempt, trace: traceId) else { return }
        if let onLinkInvalid, let reason = LinkLanding.InvalidReason(code: code, reason: TJSON.string(data["reason"])) {
            ready = nil
            revokePermit()
            onLinkInvalid(reason)
            return
        }
        if code == 30141 || code == 30148 || code == 30121 {
            stopProduct(attempt, code: code)
            return
        }
        routeFailure((code, data), traceId: traceId, effect: effect, attempt: attempt, origin: origin)
    }

    private func routeFailure(
        _ failure: (Int, TradeObject), traceId: String?, effect: ErrorEffect, attempt: PurchaseAttempt, origin: String?
    ) {
        let (code, data) = failure
        let outcome = OpenErrorAction.map(code: code, data: data)
        switch outcome.actionRaw {
        case OpenErrorActions.login:
            requireLogin(attempt, recoverGuest: code == 10001)
        case OpenErrorActions.authSheet, OpenErrorActions.authJump:
            authRequired(code: code, data: data, attempt: attempt, origin: origin)
        case OpenErrorActions.notice:
            notice(
                code: code, reason: TJSON.string(data["reason"]), outcome: outcome,
                traceId: outcome.showTrace6 ? traceId : nil, attempt: attempt
            )
        case OpenErrorActions.error:
            blocked(code: code, outcome: outcome, traceId: traceId, attempt: attempt)
        case OpenErrorActions.retryAfter:
            startBlock(effect.disableMillis ?? ErrorActionMapper.defaultRetryAfterMillis)
            toast(outcome.textKey ?? PurchaseTextKeys.rateLimited)
        case OpenErrorActions.research:
            // 30143：同平台、原样标题重新搜索（H11 同口径，TODO(N-28)）
            toast(outcome.textKey ?? PurchaseTextKeys.refExpired)
            env.open(route: PurchaseRoutes.search, params: Self.similarParams(latestCard(attempt)))
        case OpenErrorActions.refetch:
            // 30144：按这张卡的 product_key + item_ref 重取（搜索卡与详情同样），替换后等用户再点（03 §4.2，共性第 9 条）
            toast(outcome.textKey ?? PurchaseTextKeys.refExpired)
            // 补齐请求带这次尝试的固定归属（r3f NEW-03），结果合并前再比较来源：来源变了不落到页面上
            let target = latestCard(attempt)
            let reload = CardPatch.reload(expected: CardPatch.revision(target))
            env.refetchCard(target, request: attempt.source?.request) { [weak self] current, fresh in
                guard let self, sourceStillCurrent(attempt) else { return current }
                return reload(current, fresh)
            }
        case OpenErrorActions.forceUpdate:
            break
        default:
            toast(outcome.textKey ?? PurchaseTextKeys.generic, traceId: outcome.showTrace6 ? traceId : nil)
        }
    }

    func requireLogin(_ attempt: PurchaseAttempt, recoverGuest: Bool = false) {
        if let conversion {
            conversion.finish(.loginRequired)
            return
        }
        // 1xxxx：登录后沿用原键重放（BR-ID-10 细则），登记 pending_action 后进登录页
        var params = pendingParams(
            attempt.card, linkId: attempt.linkId, key: attempt.key, kind: PurchasePendingKeys.kindLogin,
            attempt: attempt
        )
        if recoverGuest, !env.loggedIn(), !env.basicMode(), let quote = LoginPurchaseQuote(attempt: attempt, spm: spm) {
            params[LoginPurchaseQuote.field] = quote.params
        }
        attempt.awaitingLogin = pending.register(params)
        env.open(route: PurchaseRoutes.login, params: [:])
    }

    /// 30101 / 30102 / 30111：记下授权上下文，弹 AuthSheet 或二选一（BR-ID-18）。
    private func authRequired(code: Int, data: TradeObject, attempt: PurchaseAttempt, origin: String?) {
        let platform = attempt.platform
        keys.authRequired(code: code)
        // 授权上下文的来源与请求归属都取自这次尝试的固定来源（第五次修复 RC-06 残余）
        authContext = AuthContext(
            code: code, linkId: attempt.linkId, data: data, attempt: attempt,
            origin: attempt.source?.origin ?? origin, request: attempt.source?.request
        )
        // 自动弹出每平台每会话最多 2 次（BR-ID-18）；用户在二选一里主动【重试】进来的不算自动弹出、不受限（共性第 10 条）
        if attempt.userAuthRetry || counter.tryAutoPop(platform) {
            pending.register(pendingParams(
                attempt.card, linkId: attempt.linkId, key: nil, kind: PurchasePendingKeys.kindAuth, attempt: attempt
            ))
            showDialog(.authSheet(platform: platform, busy: false), from: attempt)
        } else {
            // 同一会话第 3 次起不再自动拉起授权，直接给二选一（BR-ID-18）；只删本页登记的待办（共性第 44 条）
            clearOwnPending()
            showDialog(.authDeclined(platform: platform, failed: false), from: attempt)
        }
    }

    /// 提示类：auth_unavailable 只提示；50301 按平台记下（卡片映射隐藏返利、按钮禁用，新配置到达即被覆盖，共性第 5、6 条）；
    /// 30103 / 30121 / 30151 / 30153 带按钮。生成表规定只提示的其他授权码 reason（sharer_auth_invalid，CT-LOCK-01）落到末尾 Toast。
    private func notice(
        code: Int, reason: String?, outcome: OpenErrorOutcome, traceId: String?, attempt: PurchaseAttempt
    ) {
        if code == 30101 || code == 30102, reason == TradeConstants.authUnavailable {
            showDialog(.authUnavailable(textKey: outcome.textKey), from: attempt)
        } else if code == 50301 {
            let status = outcome.silent ? TradeConstants.notLaunched : TradeConstants.maintenance
            env.markPlatformStatus(attempt.platform, status: status)
            if !outcome.silent {
                toast(outcome.textKey ?? PurchaseTextKeys.maintenance, traceId: traceId)
            }
        } else if outcome.offerNoRebate || outcome.offerContact {
            showDialog(.notice(
                textKey: outcome.textKey, traceId: traceId, noRebate: outcome.offerNoRebate && attempt.shop == nil,
                contact: outcome.offerContact, retry: false
            ), from: attempt)
        } else {
            toast(outcome.textKey ?? PurchaseTextKeys.generic, traceId: traceId)
        }
    }

    /// D-31、D-35、D-36。不可推广和京东权限不足都不能把商品改成下架，更不能改跳无归因链接。
    private func stopProduct(_ attempt: PurchaseAttempt, code: Int) {
        ready = nil
        revokePermit()
        let target = latestCard(attempt)
        onProductStop?(target, code)
        if code == 30141 {
            updateCard(attempt) { card in
                var out = card
                out["availability"] = Availability.offShelf.rawValue
                return out
            }
        } else if onProductStop == nil || attempt.platform != "jd" && code == 30121 {
            toast(code == 30148 ? "no_rebate.notice" : "error.30121")
        }
    }

    private func blocked(code: Int, outcome: OpenErrorOutcome, traceId: String?, attempt: PurchaseAttempt) {
        if code == 50303 {
            showDialog(
                .notice(textKey: outcome.textKey, traceId: traceId, noRebate: true, contact: false, retry: true),
                from: attempt
            )
        } else {
            toast(outcome.textKey ?? PurchaseTextKeys.generic, traceId: traceId)
        }
    }

    /// open 上下文：`base` 卡片的价格与返利上限（OpenResponseAction 判返利归零用）。
    func openContext(_ base: TradeObject, noRebateConfirmed: Bool = false) -> TradeObject {
        var fields: TradeObject = [
            "currentPriceFen": TJSON.fen(base["final_price_fen"]).map { NSNumber(value: $0) } ?? NSNull(),
            "currentRebateMaxFen": TJSON.fen(base["rebate_max_fen"]).map { NSNumber(value: $0) } ?? NSNull(),
        ]
        if TJSON.string(base["rebate_basis"]) == TradeConstants.amountUnknown {
            fields["amountUnknown"] = true
        }
        if noRebateConfirmed {
            fields["noRebateConfirmed"] = true
        }
        return fields
    }

    /// 尝试那张卡的最新展示版本。
    func latestCard(_ attempt: PurchaseAttempt) -> TradeObject {
        CardPatch.sameCard(card, attempt.card) ? card : attempt.card
    }

    /// 用响应更新卡片（BR-PRICE-12：无论确认还是取消）；价格 / 返利字段给不全时重取权威卡片（共性第 7、8、17、26 条）。
    func patchCard(_ attempt: PurchaseAttempt, _ data: TradeObject) {
        let before = latestCard(attempt)
        cardBeforeResponse = attempt.card
        if onLinkInvalid != nil {
            // 不从 /products 补本人的返利或改走另一个 link，也不将好友的报价写进自己的商品会话。
            updateCard(attempt) { LinkLanding.displayCard(CardPatch.apply($0, data)) }
            return
        }
        // 同键重放得到相同结果：卡片不变（只换取价时间），不加版本、不发新补齐，进行中的补齐照常落下（共性第 33 条）
        guard CardPatch.changes(before, data) else {
            updateCard(attempt, bump: false) { CardPatch.apply($0, data) }
            return
        }
        let after = CardPatch.bump(CardPatch.apply(before, data))
        updateCard(attempt) { CardPatch.apply($0, data) }
        if attempt.shop == nil, conversion == nil {
            onRecheck?(after)
        }
        // 只补齐价格 / 口径字段，不整卡替换；补齐带卡片版本，旧的补齐响应不得填入新一次购买结果（共性第 17、26 条）
        if CardPatch.needsRefetch(before, data) {
            let fill = CardPatch.fill(expected: CardPatch.revision(after))
            // 补齐请求带这次尝试的固定归属交网络层只比较（r3f NEW-03）；结果合并前再比较来源：来源变了（换号、切环境、换执行器）
            // 补齐结果不落到页面、不记下
            env.refetchCard(after, request: attempt.source?.request) { [weak self] current, fresh in
                guard let self, sourceStillCurrent(attempt) else { return current }
                let merged = fill(current, fresh)
                adoptRefreshed(merged)
                return merged
            }
        }
    }

    /// 购买派生请求的结果合并前（r3f NEW-03）：发起它的尝试固定的来源仍是当前来源。只比较，不取来赋值。
    func sourceStillCurrent(_ attempt: PurchaseAttempt) -> Bool {
        originCurrent(attempt.source?.origin)
    }

    /// 补齐后的卡（共性第 30 条：券失效确认框补齐后按券额给口径词）：同一张卡、版本没变时记下。
    func adoptRefreshed(_ merged: TradeObject) {
        guard CardPatch.sameCard(card, merged), CardPatch.revision(card) == CardPatch.revision(merged) else { return }
        card = merged
        if conversion == nil {
            onRecheck?(merged)
        }
        if let shown = state.card, CardPatch.sameCard(shown, merged) {
            state.card = merged
        }
    }

    /// 写入购买结果（open 响应、30141 下架）：卡片版本加 1，之前发出的补齐 / 重新加载结果到达时认出卡片已更新、不覆盖。
    func updateCard(
        _ attempt: PurchaseAttempt, bump: Bool = true, _ transform: @escaping (TradeObject) -> TradeObject
    ) {
        let versioned: (TradeObject) -> TradeObject = bump ? { CardPatch.bump(transform($0)) } : transform
        if CardPatch.sameCard(card, attempt.card) {
            card = versioned(card)
            if let shown = state.card, CardPatch.sameCard(shown, card) {
                state.card = card
            }
        }
        env.updateCard(attempt.card, transform: versioned)
    }
}

import CouliNetwork
import Foundation

extension ProductShopController {
    /// 只有同平台的授权说明才消耗共用的自动弹出额度。主动【重试】不消耗它。
    func offerAuthorization(_ current: ShopAttempt, code: Int, data: TradeObject, userRetry: Bool) {
        let platform = current.target.platform
        let expected = code == 30111 ? "pdd" : "taobao"
        guard platform == expected, data["platform"] == nil || TJSON.string(data["platform"]) == platform else {
            toast(Self.unavailable)
            return
        }
        guard userRetry || purchase.counter.tryAutoPop(platform) else {
            retryOnly(current)
            return
        }
        current.authData = data
        present(.authorize(code))
    }

    public func authorize(_ ticket: UUID?) {
        guard let ticket, state.ticket == ticket, case let .authorize(code) = state.dialog,
              !state.busy, !purchase.gate.active, let current = attempt, validate(current),
              let data = current.authData else { return }
        if isBlocked?(current.target.platform) == true {
            contactOnly(current, code: 30153)
            return
        }
        state.busy = true
        current.externalAuth = true
        current.backgrounded = false
        current.authData = nil
        if code == 30111 {
            authorizePDD(current, data: data)
        } else {
            authorizeTaobao(current, data: data)
        }
    }

    public func retry(_ ticket: UUID?) {
        guard let ticket, state.ticket == ticket, state.dialog == .retry, !state.busy,
              !purchase.gate.active, let current = attempt, validate(current) else { return }
        if current.recheck {
            queryBindings(current)
        } else {
            send(current, userRetry: true)
        }
    }

    func retryOnly(_ current: ShopAttempt, key: String? = nil, traceId: String? = nil, recheck: Bool = false) {
        current.authData = nil
        current.returned = nil
        current.externalAuth = false
        current.recheck = recheck
        present(.retry, key: key, traceId: traceId)
    }

    /// 只有实际拉起了本次拼多多授权，且确实回来后，才允许查服务端绑定。中断的旧方案不能消费已有的 active。
    private func authorizePDD(_ current: ShopAttempt, data: TradeObject) {
        let platform = current.target.platform
        let installed = purchase.ports.installed(platform)
        guard let jump = TJSON.object(data["auth_jump"]),
              let plan = Self.validatedPlan(jump, platform: platform, installed: installed, authorizing: true) else {
            retryOnly(current)
            return
        }
        work = Task { @MainActor [weak self] in
            guard let self, validate(current) else { return }
            let outcome = await purchase.executor.execute(
                plan: plan, platform: platform, installed: installed, identity: nil,
                allowed: { [weak self] in !current.backgrounded && self?.canLaunch(current) == true }
            )
            guard validate(current, duringAuthorization: true) else { return }
            guard outcome.run.final == JumpTypes.finalOpened || outcome.run.final == JumpTypes.finalBrowser else {
                if live(current) {
                    retryOnly(current)
                } else {
                    finish()
                }
                return
            }
            current.returned = .query
            current.recheck = true
            present(nil, busy: true)
            resumeAuthorization(current)
        }
    }

    private func authorizeTaobao(_ current: ShopAttempt, data: TradeObject) {
        let launchAllowed = { @MainActor [weak self] in
            !current.backgrounded && self?.canLaunch(current) == true
        }
        let flow = TaobaoAuthFlow(
            calls: purchase.calls, group: group, webCode: purchase.webCode, baichuan: purchase.baichuan,
            keyGenerator: purchase.keyGenerator, expected: current.request,
            alive: { [weak self] in
                guard let self else { return false }
                return foreground ? live(current) : current.backgrounded && owns(current)
            },
            installed: { [weak self] in self?.purchase.ports.installed($0) ?? TradeConstants.installedUnknown },
            launchAllowed: launchAllowed, relaunchAllowed: launchAllowed
        )
        authFlow = flow
        work = Task { @MainActor [weak self] in
            guard let self, validate(current) else { return }
            let outcome = await flow.run(platform: current.target.platform, initial: data)
            guard validate(current, duringAuthorization: true) else { return }
            authFlow = nil
            current.returned = .taobao(outcome)
            resumeAuthorization(current)
        }
    }

    /// 只接续这一页同一份仍有效的授权结果。每个结果最多消费一次，后台、反馈覆盖期间绝不外跳。
    func resumeAuthorization(_ current: ShopAttempt) {
        guard let result = current.returned, live(current) else { return }
        if case .query = result, !current.backgrounded {
            return
        }
        current.returned = nil
        current.externalAuth = false
        if purchase.gate.active {
            retryOnly(current, key: PurchaseTextKeys.rateLimited)
            return
        }
        switch result {
        case .query:
            queryBindings(current)
        case .taobao(.bound):
            send(current)
        case let .taobao(.requestFailed(result)):
            authorizationFailed(result, current, recheck: false)
        case .taobao(.failed), .taobao(.cancelled):
            retryOnly(current)
        case .taobao(.launchBlocked), .taobao(.abandoned):
            finish()
        }
    }

    private func queryBindings(_ current: ShopAttempt) {
        guard validate(current), !purchase.gate.active else { return }
        if isBlocked?(current.target.platform) == true {
            contactOnly(current, code: 30153)
            return
        }
        current.recheck = true
        present(nil, busy: true)
        work = Task { @MainActor [weak self] in
            guard let self, validate(current) else { return }
            let result = await purchase.calls.send(
                ApiCall(operationId: TradeOperations.listUnionBindings), group: group, expected: current.request
            )
            guard validate(current) else { return }
            guard case let .success(data, _, _) = result else {
                authorizationFailed(result, current, recheck: true)
                return
            }
            let rows = TJSON.objects(TJSON.parse(data)?["items"]).filter {
                TJSON.string($0["platform"]) == current.target.platform
            }
            if rows.contains(where: { TJSON.string($0["status"]) == "blocked" }) {
                contactOnly(current, code: 30153)
            } else if rows.count == 1, TJSON.string(rows.first?["status"]) == TradeConstants.active {
                send(current)
            } else {
                retryOnly(current)
            }
        }
    }

    /// 查询失败才允许原地重查。取授权地址、取凭据失败时不能拿历史 active 充当本次授权成功。
    private func authorizationFailed(_ result: ApiResult, _ current: ShopAttempt, recheck: Bool) {
        guard case let .failure(code, _, data, traceId, _, _) = result else {
            retryOnly(current, key: PurchaseTextKeys.network, recheck: recheck)
            return
        }
        let fields = TJSON.parse(data) ?? [:]
        let outcome = OpenErrorAction.map(code: code, data: fields)
        if code == 30153 || code == 30151 {
            contactOnly(current, code: code)
        } else if [10001, 10405, 30146, 50301, 50303].contains(code)
            || TJSON.string(fields["reason"]) == TradeConstants.authUnavailable {
            handleFailure(result, current, userRetry: false)
        } else {
            let millis = TradeResults.disableMillis(result)
            if millis > 0 {
                purchase.startBlock(millis)
            }
            retryOnly(
                current, key: outcome.textKey, traceId: outcome.showTrace6 ? traceId : nil,
                recheck: recheck && (code == 42901 || outcome.showTrace6)
            )
        }
    }
}

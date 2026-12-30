import CouliNetwork
import Foundation

extension ProductShopController {
    /// 每次是真实的进店点击或其授权恢复，新请求新键。只传契约字段，商品引用不改写。
    func send(_ current: ShopAttempt, userRetry: Bool = false) {
        guard validate(current), !purchase.gate.active else { return }
        let target = current.target
        if isBlocked?(target.platform) == true {
            contactOnly(current, code: 30153)
            return
        }
        let installed = purchase.ports.installed(target.platform)
        if target.platform == "taobao", installed == TradeConstants.installedFalse {
            toast("trade.not_installed")
            return
        }
        var fields: TradeObject = ["platform": target.platform, "installed": installed]
        if let ref = target.itemRef {
            fields["item_ref"] = ref
        }
        let call = ApiCall(
            operationId: "openProductShop", pathParams: ["product_key": target.productKey],
            body: TJSON.encode(fields), idempotencyKey: purchase.keyGenerator()
        )
        current.authData = nil
        current.recheck = false
        present(nil, busy: true)
        work = Task { @MainActor [weak self] in
            guard let self, validate(current) else { return }
            let result = await purchase.calls.send(call, group: group, expected: current.request)
            guard validate(current) else { return }
            guard case let .success(data, _, _) = result else {
                handleFailure(result, current, userRetry: userRetry)
                return
            }
            guard let jump = TJSON.object(TJSON.parse(data)?["jump"]) else {
                toast(Self.unavailable)
                return
            }
            await execute(jump, current, installed: installed)
        }
    }

    func handleFailure(_ result: ApiResult, _ current: ShopAttempt, userRetry: Bool) {
        let millis = TradeResults.disableMillis(result)
        if millis > 0 {
            purchase.startBlock(millis)
        }
        guard case let .failure(code, _, data, traceId, _, _) = result else {
            toast(PurchaseTextKeys.network)
            return
        }
        let fields = TJSON.parse(data) ?? [:]
        let outcome = OpenErrorAction.map(code: code, data: fields)
        switch code {
        case 30146, 50303:
            toast(Self.unavailable)
        case 30151, 30153:
            contactOnly(current, code: code)
        case 30101, 30102, 30111:
            if outcome.actionRaw == OpenErrorActions.notice {
                toast(outcome.textKey ?? Self.unavailable)
            } else {
                offerAuthorization(current, code: code, data: fields, userRetry: userRetry)
            }
        case 10001:
            finish()
            purchase.env.open(route: PurchaseRoutes.login, params: [:])
        case 50301:
            markUnavailable(current.target.platform, outcome: outcome, traceId: traceId)
        case 10405:
            finish()
        default:
            toast(outcome.textKey ?? Self.unavailable, traceId: outcome.showTrace6 ? traceId : nil)
        }
    }

    private func markUnavailable(_ platform: String, outcome: OpenErrorOutcome, traceId: String?) {
        let status = outcome.silent ? TradeConstants.notLaunched : TradeConstants.maintenance
        purchase.env.markPlatformStatus(platform, status: status)
        if outcome.silent {
            finish()
        } else {
            toast(outcome.textKey ?? PurchaseTextKeys.maintenance, traceId: traceId)
        }
    }

    func contactOnly(_ current: ShopAttempt, code: Int) {
        current.authData = nil
        current.recheck = false
        present(.contact, key: "error.\(code)")
        if code == 30153 {
            onBlocked?(current.target.platform)
        }
    }

    /// 仅执行服务端原样返回的跳转步骤。进店没有口令，也不能降级到自拼的普通店铺地址。
    private func execute(_ jump: TradeObject, _ current: ShopAttempt, installed: String) async {
        let platform = current.target.platform
        if isBlocked?(platform) == true {
            contactOnly(current, code: 30153)
            return
        }
        guard let plan = Self.validatedPlan(jump, platform: platform, installed: installed) else {
            toast(Self.unavailable)
            return
        }
        let outcome = await purchase.executor.execute(
            plan: plan, platform: platform, installed: installed, identity: nil,
            allowed: { [weak self] in self?.canLaunch(current) == true },
            confirmBrowser: { [weak self] in await self?.confirmBrowser(current) == true }
        )
        guard validate(current) else { return }
        if outcome.run.final == JumpTypes.finalOpened || outcome.run.final == JumpTypes.finalBrowser
            || outcome.cancelled || outcome.stopped {
            finish()
        } else {
            toast(Self.unavailable)
        }
    }

    func canLaunch(_ current: ShopAttempt) -> Bool {
        live(current) && !purchase.gate.active && isBlocked?(current.target.platform) != true
    }

    private func confirmBrowser(_ current: ShopAttempt) async -> Bool {
        guard canLaunch(current) else { return false }
        present(.browser, busy: true)
        let ticket = state.ticket
        await purchase.sleep(purchase.browserNoticeMillis)
        guard canLaunch(current), state.ticket == ticket else { return false }
        present(nil, busy: true)
        return true
    }

    /// 淘宝未安装由点击入口直接提示；京东未安装只取服务端给的浏览器步骤。
    /// 授权方案只收 AuthJumpStep。任何入口都不接受复制口令。
    static func validatedPlan(
        _ plan: TradeObject, platform: String, installed: String, authorizing: Bool = false
    ) -> TradeObject? {
        guard let primary = TJSON.object(plan["primary"]), let fallbacks = plan["fallbacks"] as? [TradeObject],
              TJSON.string(plan["expire_at"]) != nil else { return nil }
        let steps = [primary] + fallbacks
        guard steps.allSatisfy({ step in
            guard let value = TJSON.string(step["value"]),
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let type = TJSON.string(step["type"]) else { return false }
            switch type {
            case JumpTypes.sdk: return !authorizing && platform == "taobao"
            case JumpTypes.scheme, JumpTypes.universalLink, JumpTypes.h5: return true
            default: return false
            }
        }) else { return nil }
        guard !authorizing, platform == "jd", installed == TradeConstants.installedFalse else { return plan }
        let browser = steps.filter { TJSON.string($0["type"]) == JumpTypes.h5 }
        guard let first = browser.first else { return nil }
        var selected = plan
        selected["primary"] = first
        selected["fallbacks"] = Array(browser.dropFirst())
        return selected
    }
}

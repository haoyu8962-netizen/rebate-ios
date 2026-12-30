import BridgeHost
import Combine
import CouliNetwork
import Foundation
import Router
import Web

extension AppWeb {
    var interceptProducts: Bool {
        WebConfigReader.flag(
            configJson: configJson, name: "external_page.product_intercept", defaultValue: false
        )
    }

    /// BR-ATTR-29 ②a：这一步只做识别。ParseInputRequest 仅有 clipboard、search、share_ext，
    /// 用普通链接查询 search。购买时由原生详情页单独发起，来源只进 spm。
    func productIntent(url: String, platform: String, container: UUID?) -> Task<ExternalProductOutcome, Never> {
        let text = ProductIntentURL.withoutFragment(url)
        guard let container, routing.router.path.last?.id == container,
              routing.router.path.last?.route == RoutePolicy.externalPage,
              allowsProduct(text, platform: platform)
        else { return Task { .abandoned } }
        guard text.unicodeScalars.count <= 4000, let target = URL(string: text),
              target.user == nil, target.password == nil, target.scheme == "https",
              let data = try? JSONEncoder().encode(["scene": "search", "text": text]),
              let body = String(bytes: data, encoding: .utf8)
        else { return Task { .unresolved } }

        let owner = network.ownershipNow()
        if productGateOwner != owner {
            productGateOwner = owner
            productGate.reset()
        }
        guard !productGate.active, clipboard?.blockActive != true else { return Task { .unresolved } }
        let call = ApiCall(
            operationId: "parseInput", body: body, forceUpdateByCaller: true
        )
        // 在导航回调中同步固定来源和会话。中间即使只覆盖后又返回，也不能用旧页的响应打开商品。
        let lifetime = BridgeCallValidity()
        let observer = routing.router.$path.sink { path in
            if path.last?.id != container {
                lifetime.revoke()
            }
        }
        return Task { @MainActor [weak self] in
            defer { observer.cancel() }
            guard let self, !Task.isCancelled, lifetime.isValid,
                  allowsProduct(text, platform: platform) else { return .abandoned }
            let result = await withTaskCancellationHandler {
                await network.client.send(
                    call, isValid: { lifetime.isValid }, sendAllowed: productGate.sendAllowed, expected: owner
                )
            } onCancel: { lifetime.revoke() }
            guard !Task.isCancelled, lifetime.isValid, allowsProduct(text, platform: platform),
                  network.ownershipNow() == owner else { return .abandoned }
            return finishProduct(result, platform: platform)
        }
    }

    private func allowsProduct(_ url: String, platform: String) -> Bool {
        guard interceptProducts, callerState(fromForceUpdatePage: false).privacy == BridgePrivacy.consented,
              !AuthPages.isAuthPage(url) else { return false }
        let decision = externalPolicy.decide(
            url: url, isMainFrame: true, isNewWindow: false, table: externalPolicy.table(json: linkPatternsJson)
        )
        return decision.actionRaw == ExternalNavAction.toNativeProduct && decision.match?.platform == platform
    }

    private func rateLimitProduct(_ milliseconds: Int64?) {
        let duration = milliseconds.flatMap { $0 > 0 ? $0 : nil } ?? ErrorActionMapper.defaultRetryAfterMillis
        productGate.start(duration)
        clipboard?.block(duration)
    }

    private func finishProduct(_ result: ApiResult, platform: String) -> ExternalProductOutcome {
        switch result {
        case let .failure(code, _, data, _, effect, _):
            if code == 42901 {
                rateLimitProduct(effect.disableMillis)
            }
            if code == 10405, effect.kind == .forceUpdate {
                let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                let minimum = (object?["min_supported_version"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                update.on10405(minSupported: minimum)
                return .abandoned
            }
            return .unresolved
        case let .success(data?, _, _):
            guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = envelope["results"] as? [[String: Any]]
            else { return .unresolved }
            if rows.contains(where: { $0["error_code"] as? Int == 10405 }) {
                update.onServerForced()
                return .abandoned
            }
            if rows.contains(where: { $0["error_code"] as? Int == 42901 }) {
                rateLimitProduct(nil)
            }
            return openParsedProduct(rows, platform: platform)
        default:
            return .unresolved
        }
    }

    private func openParsedProduct(_ rows: [[String: Any]], platform: String) -> ExternalProductOutcome {
        // 一条网址只信单个明确、同平台命中。item_ref 可能为空，不能拿外部网址、原始命中内容补它。
        guard rows.count == 1, let row = rows.first, row["error_code"] == nil,
              let hit = row["hit"] as? [String: Any], hit["platform"] as? String == platform,
              let card = row["card"] as? [String: Any], card["platform"] as? String == platform,
              let key = card["product_key"] as? String,
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .unresolved }
        var values: [String: JSONValue] = ["platform": .string(platform), "product_key": .string(key)]
        if let ref = card["item_ref"], !(ref is NSNull) {
            guard let value = ref as? String else { return .unresolved }
            values["item_ref"] = .string(value)
        }
        let decision = routing.router.open(RouteRequest(
            route: AppSearchRoutes.productDetail, values: values, from: .inApp
        ))
        return decision.kind == .open || decision.kind == .openReadonly ? .opened : .unresolved
    }
}

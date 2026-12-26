#if DEBUG
import Foundation
import MeCore

extension DebugFakeWallet {
    // 仅本地服务、显式打开路由的场景。与订单和幂等结果一样在 lock 内使用。
    func challenge(_ state: [String: String], at origin: String) -> Bool {
        !verifiedDevice && state["challenge"] != nil && state["at"] == origin &&
            DebugRouteAvailability.requested().contains(Reverification.route)
    }

    func challengeDeletion(_ headers: [String: String]) -> Reply? {
        let state = options
        guard challenge(state, at: "deletion") else { return nil }
        guard stepUpPassed(headers, action: "account_deletion", state) else { return fail(10003) }
        return fail(10010, data: Self.json(["method": "manual"]))
    }

    func reverify(_ method: String, path: String, body: [String: Any], state: [String: String]) -> Reply? {
        guard let mode = state["challenge"], DebugRouteAvailability.requested().contains(Reverification.route)
        else { return nil }
        switch (method, path) {
        case ("GET", "/v1/me/reverify"):
            let providers = mode == "oauth" ? ["apple", "wechat"] : []
            if verifiedDevice || mode == "passed" {
                return ok(["required": false, "method": NSNull(), "providers": [],
                           "fail_limit": NSNull(), "fail_remaining": NSNull()] as [String: Any])
            }
            if mode == "manual" {
                return ok(["required": true, "method": "manual", "providers": [],
                           "fail_limit": NSNull(), "fail_remaining": NSNull()] as [String: Any])
            }
            return ok(["required": true, "method": mode == "oauth" ? mode : "id_number", "providers": providers,
                       "fail_limit": 5, "fail_remaining": 3] as [String: Any])
        case ("POST", "/v1/me/reverify/id-number"):
            guard (body["id_no"] as? String)?.isEmpty == false else { return fail(20001) }
            if mode == "limit" || mode == "mismatch" {
                return fail(20005, data: Self.json(["fail_limit": 5, "fail_remaining": mode == "limit" ? 0 : 2]))
            }
        case ("POST", "/v1/me/reverify/oauth"):
            guard mode == "oauth", body["attempt_id"] != nil, body["action"] == nil,
                  body["code"] != nil || (body["authorization_code"] != nil && body["identity_token"] != nil) else {
                return fail(20004)
            }
        default: return nil
        }
        verifiedDevice = true
        return ok(["passed": true])
    }
}
#endif

#if DEBUG
import Foundation

/// APP-13b 仅本机假服务。开放查询和分享者授权失效两类回答，其他购买走原交易假服务。
enum DebugLinkLanding {
    static func answer(path: String, request: URLRequest) -> DebugFakeTrade.Answer? {
        guard path.hasPrefix("/v1/links/"), DebugRouteAvailability.requested().contains("LinkLanding") else {
            return nil
        }
        if path == "/v1/links/t-link-auth/open", request.httpMethod == "POST" {
            return DebugFakeTrade.Answer(code: 30102, data: #"{"reason":"sharer_auth_invalid"}"#)
        }
        guard request.httpMethod == "GET" else { return nil }
        let id = String(path.dropFirst("/v1/links/".count))
        guard ["t-link-owner", "t-link-auth", "t-price", "t-expired", "t-offshelf", "t-link-other"].contains(id),
              var card = DebugFakeTrade.product("tb:" + id) else {
            return DebugFakeTrade.Answer(code: 30144, data: "{}")
        }
        for key in ["rebate_basis", "rebate_min_fen", "rebate_max_fen", "est_net_price_fen", "cta"] {
            card[key] = nil
        }
        card["disclaimer_keys"] = ["price_basis"]
        let member = request.value(forHTTPHeaderField: "Authorization") != nil
        let response: [String: Any] = [
            "link_kind": id == "t-link-other" ? "other" : "share",
            "viewer_is_sharer": id == "t-link-owner" && member,
            "product_card": card,
            "quoted_at": "2026-10-02T09:30:00+08:00",
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: response),
              let string = String(data: data, encoding: .utf8) else { return nil }
        return DebugFakeTrade.Answer(code: 0, data: string)
    }
}
#endif

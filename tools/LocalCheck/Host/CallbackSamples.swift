import Foundation
import Router
import Trade

/// 仅在内存内构造并解析样例，结果不带 URL、授权参数或路由参数。
enum CallbackSample: String, CaseIterable {
    case valid = "tb_valid"
    case error = "tb_error"
    case missing = "tb_missing"
    case duplicate = "tb_duplicate"
    case wrongHost = "tb_wrong_host"
    case scheme, https, foreign, wechat

    var id: String {
        "callback." + rawValue
    }

    private var group: String {
        switch self {
        case .scheme, .https, .foreign: "couli"
        case .wechat: "wechat"
        default: "taobao"
        }
    }

    private var raw: String {
        let prefix = "couli://auth/taobao?"
        switch self {
        case .valid: return prefix + "code=sample&state=test"
        case .error: return prefix + "error=1&state=test"
        case .missing: return prefix + "code=sample"
        case .duplicate: return prefix + "code=sample&state=test&state=test"
        case .wrongHost: return "couli://other/taobao?code=sample&state=test"
        case .scheme: return "couli://r/Search"
        case .https: return "https://sample.example.invalid/r/Search"
        case .foreign: return "https://other.example.invalid/r/Search"
        case .wechat: return ""
        }
    }

    private var expected: String {
        switch self {
        case .valid, .scheme, .https: "accepted"
        case .error: "incomplete"
        case .wechat: "simulated"
        default: "rejected"
        }
    }

    func run() -> LabRecord {
        let result = resolve()
        return LabRecord(
            id: id, page: .callback, group: group, passed: result == expected, details: ["result": result]
        )
    }

    private func resolve() -> String {
        switch self {
        case .wechat:
            return "simulated"
        case .scheme, .https, .foreign:
            let config = DeepLinkConfig(schemes: ["couli"], hosts: ["sample.example.invalid"])
            guard let route = DeepLinkParser.parse(url: raw, config: config) else { return "rejected" }
            return route.route == "Search" ? "accepted" : "unexpected"
        default:
            switch WebCodeCallbackParser.parse(raw) {
            case let .code(code, state): return code == "sample" && state == "test" ? "accepted" : "unexpected"
            case let .incomplete(state): return state == "test" ? "incomplete" : "unexpected"
            case nil: return "rejected"
            }
        }
    }
}

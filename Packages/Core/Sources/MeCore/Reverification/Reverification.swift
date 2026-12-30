import CouliNetwork
import Foundation

/// 旧号核实（BR-WDR-01）。只传递服务端针对当前设备给出的方式，外部入口不能指定身份。
public enum Reverification {
    public static let route = "Reverify"
    public static let errorKey = "error.10010"
    public static let status = "getReverify"
    static let idCheck = "reverifyByIdNumber"
    static let providerCheck = "reverifyByOauth"
    static let startAttempt = "createOauthAttempt"

    public enum Provider: String, Equatable, Sendable {
        case wechat, apple
    }

    public enum Step: Equatable, Sendable {
        case idle, loading, failed
        case identity(limit: Int)
        case authorize([Provider])
        case manual
        case passed
    }

    public enum Authorization: Sendable {
        case wechat(code: String)
        case apple(token: String, code: String)
        case cancelled
        case failed

        func fields(for provider: Provider) -> [String: String]? {
            switch (provider, self) {
            case let (.wechat, .wechat(code)) where !code.isEmpty:
                ["code": code]
            case let (.apple, .apple(token, code)) where !token.isEmpty && !code.isEmpty:
                ["identity_token": token, "authorization_code": code]
            default: nil
            }
        }
    }

    public static func validID(_ value: String) -> Bool {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // 格式由服务端判定。这里只做空值和契约长度检查。
        return !value.isEmpty && value.count <= 32
    }

    static func decode(_ data: Data?, supported: (Provider) -> Bool) -> Step? {
        guard let data, let value = try? JSONDecoder().decode(ReverifyStatus.self, from: data) else { return nil }
        if !value.required {
            guard value.method == nil, value.providers.isEmpty,
                  value.failLimit == nil, value.failRemaining == nil else { return nil }
            return .passed
        }
        if value.method == "manual" {
            return .manual
        }
        guard let limit = value.failLimit, let remaining = value.failRemaining,
              limit > 0, (0...limit).contains(remaining) else { return nil }
        if remaining == 0 {
            return .manual
        }
        switch value.method {
        case "id_number": return value.providers.isEmpty ? .identity(limit: limit) : nil
        case "oauth":
            var seen = Set<Provider>()
            let supported = value.providers.compactMap(Provider.init(rawValue:))
                .filter { seen.insert($0).inserted && supported($0) }
            return supported.isEmpty ? .manual : .authorize(supported)
        default: return nil
        }
    }

    struct Passed: Decodable {
        let passed: Bool
    }

    struct Method: Decodable {
        let method: String
    }

    static func post(_ operation: String, values: [String: String]) -> ApiCall? {
        guard let bytes = try? JSONEncoder().encode(values),
              let body = String(bytes: bytes, encoding: .utf8) else { return nil }
        let key = operation == startAttempt ? nil : UUID().uuidString.lowercased()
        return ApiCall(operationId: operation, body: body,
                       idempotencyKey: key, requiresSession: true)
    }
}

/// 实现方只能做一次授权。不能创建登录态、绑定账号或处理二次验证。
@MainActor
public protocol ReverifyAuthorization: AnyObject {
    func available(_ provider: Reverification.Provider) -> Bool
    func authorize(_ provider: Reverification.Provider, nonce: String) async -> Reverification.Authorization
    func cancel()
}

struct ReverifyStatus: Decodable {
    let required: Bool
    let method: String?
    let providers: [String]
    let failLimit: Int?
    let failRemaining: Int?

    enum CodingKeys: String, CodingKey {
        case required, method, providers
        case failLimit = "fail_limit"
        case failRemaining = "fail_remaining"
    }
}

struct ReverifyCount: Decodable {
    let limit: Int
    let remaining: Int

    enum CodingKeys: String, CodingKey {
        case limit = "fail_limit"
        case remaining = "fail_remaining"
    }
}

struct ReverifyAttempt: Decodable {
    let id: String
    let nonce: String
    enum CodingKeys: String, CodingKey {
        case id = "attempt_id"
        case nonce
    }
}

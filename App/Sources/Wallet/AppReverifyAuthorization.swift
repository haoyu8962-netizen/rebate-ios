import Login
import MeCore

/// 核实专用的新授权实例，复用相同的平台开关。不调用登录、合并或换绑接口。
@MainActor
final class AppReverifyAuthorization: ReverifyAuthorization {
    private let adapters = AppLogin.authorizers()
    private var active: ThirdPartyAuthorizer?

    func available(_ provider: Reverification.Provider) -> Bool {
        guard let adapter = adapters[provider.rawValue], adapter.provider == provider.rawValue else { return false }
        return adapter.available && adapter.installed != false
    }

    func authorize(_ provider: Reverification.Provider, nonce: String) async -> Reverification.Authorization {
        guard active == nil, available(provider), let adapter = adapters[provider.rawValue] else { return .failed }
        active = adapter
        defer {
            if active === adapter {
                active = nil
            }
        }
        let result = await adapter.authorize(nonce: nonce)
        guard active === adapter, !Task.isCancelled else { return .cancelled }
        switch result {
        case let .credential(.wechat(code)): return .wechat(code: code)
        case let .credential(.apple(token, code)): return .apple(token: token, code: code)
        case .cancelled: return .cancelled
        case .unavailable, .failed: return .failed
        }
    }

    func cancel() {
        let adapter = active
        active = nil
        adapter?.abort()
    }
}

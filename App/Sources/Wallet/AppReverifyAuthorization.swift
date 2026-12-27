import Foundation
import Login
import MeCore

/// 核实专用的新授权实例，复用相同的平台开关。不调用登录、合并或换绑接口。
@MainActor
final class AppReverifyAuthorization: ReverifyAuthorization {
    private let adapters: [String: ThirdPartyAuthorizer]
    private var active: (id: UUID, adapter: ThirdPartyAuthorizer)?

    init(adapters: [String: ThirdPartyAuthorizer] = AppLogin.authorizers()) {
        self.adapters = adapters
    }

    func available(_ provider: Reverification.Provider) -> Bool {
        guard let adapter = adapters[provider.rawValue], adapter.provider == provider.rawValue else { return false }
        return adapter.available && adapter.installed != false
    }

    func authorize(_ provider: Reverification.Provider, nonce: String) async -> Reverification.Authorization {
        guard active == nil, available(provider), let adapter = adapters[provider.rawValue] else { return .failed }
        // 同一平台的适配器会复用。取消后旧任务可能晚于新一轮返回，只能结束自己那次等待。
        let id = UUID()
        active = (id, adapter)
        defer {
            if active?.id == id {
                active = nil
            }
        }
        let result = await adapter.authorize(nonce: nonce)
        guard active?.id == id, !Task.isCancelled else { return .cancelled }
        switch result {
        case let .credential(.wechat(code)): return .wechat(code: code)
        case let .credential(.apple(token, code)): return .apple(token: token, code: code)
        case .cancelled: return .cancelled
        case .unavailable, .failed: return .failed
        }
    }

    func cancel() {
        let adapter = active?.adapter
        active = nil
        adapter?.abort()
    }
}

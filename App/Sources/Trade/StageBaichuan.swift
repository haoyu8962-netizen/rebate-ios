#if DEBUG && STAGING && COULI_BAICHUAN
import Foundation
import Network
import TradeJump
import UIKit

/// 仅专用 Staging 设备工程提供 Objective-C 入口。启动前必须登记回调，正常工程不链接 SDK。
@MainActor
final class StageBaichuan {
    let adapter: BaichuanAuthorization
    private var monitor: NWPathMonitor?
    private var round: UUID?

    init?(bundle: Bundle = .main) {
        guard bundle.object(forInfoDictionaryKey: "CouliBuildConfiguration") as? String == "Staging",
              let types = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]],
              let queries = bundle.object(forInfoDictionaryKey: "LSApplicationQueriesSchemes") as? [String],
              Set(["tbopen", "tmall", "taobaolite"]).isSubset(of: Set(queries)) else { return nil }
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.filter { $0.hasPrefix("tbopen") }
        guard schemes.count == 1, let scheme = schemes.first,
              let adapter = BaichuanAuthorization(service: IOSBaichuanService(), callbackScheme: scheme)
        else { return nil }
        self.adapter = adapter
    }

    func start(onFailure: @escaping @MainActor () -> Void) {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        let cycle = UUID()
        round = cycle
        adapter.consented(onStartupFailure: onFailure)
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, round == cycle else { return }
                adapter.networkChanged(available: available)
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.couli.app.taobao.connectivity"))
    }

    func withdraw() {
        round = nil
        monitor?.cancel()
        monitor = nil
        adapter.withdraw()
    }
}

@MainActor
private final class IOSBaichuanService: BaichuanAuthorizationService {
    func start(_ reply: @escaping @MainActor (Bool) -> Void) {
        CLBaichuanStart { success in
            Task { @MainActor in reply(success) }
        }
    }

    func authorize(appKey: String, reply: @escaping @MainActor (BaichuanAuthResult) -> Void) {
        guard UIApplication.shared.applicationState == .active,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
              .first(where: { $0.activationState == .foregroundActive }),
              var owner = scene.keyWindow?.rootViewController else { return reply(.failed) }
        while let next = owner.presentedViewController {
            owner = next
        }
        guard !owner.isBeingDismissed, !owner.isBeingPresented, owner.viewIfLoaded?.window != nil else {
            return reply(.failed)
        }
        CLBaichuanAuthorize(appKey, owner) { cancelled, token, seconds in
            Task { @MainActor in
                if cancelled {
                    return reply(.cancelled)
                }
                guard let token, !token.isEmpty, let seconds, let lifetime = Int64(seconds), lifetime > 0 else {
                    return reply(.failed)
                }
                reply(.token(accessToken: token, expiresIn: lifetime))
            }
        }
    }

    func handleCallback(_ url: URL) -> Bool {
        CLBaichuanConsumeURL(url)
    }
}
#endif

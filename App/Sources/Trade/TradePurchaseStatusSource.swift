import ProductSearch
import Purchase
import Trade

/// 点击结果确认的平台状态并入配置（列表、详情的卡片映射与点击前核对都先读它，共性第 5、6 条）。
@MainActor
final class TradePurchaseStatusSource: PurchaseStatusSource {
    private let config: AppConfig
    private let overrides: PlatformStatusOverrides

    init(config: AppConfig, overrides: PlatformStatusOverrides) {
        self.config = config
        self.overrides = overrides
    }

    func purchaseStatus(platform: String) -> String? {
        config.purchaseStatus(platform: platform, override: overrides.status(platform))
    }

    func observePurchaseStatus(_ handler: @escaping @MainActor () -> Void) -> SearchObservation {
        let configObservation = config.observePurchaseStatus(handler)
        let cancelOverrides = overrides.subscribe(handler)
        return SearchObservation {
            MainActor.assumeIsolated {
                configObservation.cancel()
                cancelOverrides()
            }
        }
    }
}

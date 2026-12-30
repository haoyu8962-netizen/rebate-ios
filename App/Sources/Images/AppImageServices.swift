import DesignSystem
import Foundation
import Home

/// 图片响应按独立 URLCache 统计。设置清理时先撤销图片下载，再清理两个网页容器的缓存。
@MainActor
enum AppImageServices {
    static func system(permissions: AppPermissions?) -> IOSMeSystem {
        let pictures = ProductImageLoader.shared
        return IOSMeSystem(permissions: permissions, urlCache: pictures.responseCache) {
            HomePopupAnimations.shared.clear()
            pictures.clear()
            await IOSMeSystem.removeWebKitCaches()
        }
    }

    #if DEBUG
    static func useLocalImages() {
        var protocols: [URLProtocol.Type] = [DebugFakeSearchImages.self, DebugFakeShareImages.self]
        if DebugFakeProductCards.isActive {
            protocols.insert(DebugFakeProductImages.self, at: 0)
        }
        if DebugHomeVisual.shared != nil {
            protocols.insert(DebugHomeVisualNetworkGuard.self, at: 0)
        }
        ProductImageLoader.shared.configure(protocolClasses: protocols)
    }
    #endif
}

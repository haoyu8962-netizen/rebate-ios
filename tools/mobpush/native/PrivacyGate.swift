#if !COULI_PUSH_LINK || !STAGING || !DEBUG
#error("仅用于独立 Staging 工程")
#endif
import MobPush
import Privacy
import UIKit

extension PrivacyGate {
    /// onConsented(now:) 注册的 push 步骤在 SDK 完成同意回传后回到这里。
    /// 本处再次核验同一实例的有效决定和提示状态，失效不能继续注册 APNs。
    @MainActor
    func onConsentedForPush() -> Bool {
        guard allowsPush else { return false }
        // 不把消息正文、链接和点击回调交给 SDK 决定路由。唯一入口为 AppNotificationDelegate 的服务端回查。
        MobPush.setAutomaticHandleNotification(false)
        MobPush.setAPNsForProduction(false)
        MobPush.stopScene()
        if MobPush.isPushStopped() {
            MobPush.restart()
        }
        MobPush.reconnectTCPConnection()
        let options = MPushNotificationConfiguration()
        options.types = [.badge, .sound, .alert]
        MobPush.setupNotification(options)
        UIApplication.shared.registerForRemoteNotifications()
        return true
    }
}

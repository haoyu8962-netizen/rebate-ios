import UIKit

/// 仅转发注册结果。通知点击仍走原来的 message_id 校验和后端回查，不透传负载或路由。
extension AppNotificationDelegate {
    func application(_: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        (me?.pushSource as? StagedPushSource)?.registered(deviceToken)
    }

    func application(_: UIApplication, didFailToRegisterForRemoteNotificationsWithError _: any Error) {
        (me?.pushSource as? StagedPushSource)?.registrationFailed()
    }
}

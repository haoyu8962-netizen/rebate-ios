import UIKit
import UserNotifications

/// APP-12 只接系统的远程通知点击。设置委托不请求权限、不注册 APNs、不启动 MobPush。
/// 在 didFinishLaunching 返回前安装，冷启动、后台与前台统一走 didReceive，不重放 launchOptions。
@MainActor
final class AppNotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var me: AppMe?

    func application(
        _: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let request = response.notification.request
        guard let messageId = Self.messageId(
            remote: request.trigger is UNPushNotificationTrigger,
            action: response.actionIdentifier,
            userInfo: request.content.userInfo
        ) else { return }
        // 返回给系统前只交给路由排队或发起任务，不占用回调等服务端回查。
        await receive(messageId)
    }

    private func receive(_ messageId: String) {
        me?.openPush(messageId)
    }

    /// 丢弃任何附带的 route、url、params 等。只接受 04 §5 约定的 UUIDv7，绝不拼接任意路径。
    nonisolated static func messageId(
        remote: Bool, action: String, userInfo: [AnyHashable: Any]
    ) -> String? {
        guard remote, action == UNNotificationDefaultActionIdentifier,
              let value = userInfo["message_id"] as? String,
              PushMessage.isValid(value) else { return nil }
        return value
    }
}

#if !COULI_PUSH_LINK || !STAGING || !DEBUG
#error("MobPush 只允许在隔离的 Staging 链接工程编译")
#endif

import MOBFoundation
import MobPush
import Privacy
import UIKit
import UserNotifications

/// 关闭这一版 SDK 隐私代理提供的全部可选主动采集，也不向 SDK 提供替代值。
/// 同一字段存在新旧两组选择器。保留两组，不能只依靠清单或系统权限。
private final class MinimalPushPrivacy: NSObject, MOBFoundationPrivacyDelegate {
    func isLocInfoEnable() -> Bool {
        false
    }

    func isWiFiInfoEnable() -> Bool {
        false
    }

    func isWInfoEnable() -> Bool {
        false
    }

    func isIdfvEnable() -> Bool {
        false
    }

    func isIvStrEnable() -> Bool {
        false
    }

    func isIdfaEnable() -> Bool {
        false
    }

    func isIStrEnable() -> Bool {
        false
    }

    func isIpEnable() -> Bool {
        false
    }

    func isIInfoEnable() -> Bool {
        false
    }

    func isSocietyPlatformDataEnable() -> Bool {
        false
    }

    func isDeviceNetInfoEnable() -> Bool {
        false
    }

    func isScreenInfoEnable() -> Bool {
        false
    }

    func kbiAtAir() -> Bool {
        false
    }
}

/// 不读取环境、文件或全局配置。只有单独的真机联调工程可以显式注入经审核的沙盒设置。
@MainActor
enum MobPushAssembly {
    struct Sandbox {
        let bundle: String
        let appKey: String
    }

    static var configuration: () -> Sandbox? = { nil }

    static func make() -> StagedPushSource {
        StagedPushSource(authorized: {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            return settings.authorizationStatus == .authorized
        }, makeDriver: { gate in
            guard let item = configuration(), !item.appKey.isEmpty, item.bundle == Bundle.main.bundleIdentifier,
                  !item.appKey.contains(where: \.isWhitespace) else { return nil }
            return MobDriver(gate: gate, appKey: item.appKey)
        })
    }
}

@MainActor
private final class MobDriver: NSObject, PushRegistrationDriver {
    private weak var gate: PrivacyGate?
    private let appKey: String
    private let privacy = MinimalPushPrivacy()
    private var changed: (@MainActor () -> Void)?
    private var listening = false

    init(gate: PrivacyGate, appKey: String) {
        self.gate = gate
        self.appKey = appKey
    }

    func prepare(_ completion: @escaping @MainActor (Bool) -> Void) {
        guard let gate, gate.allowsPush else {
            completion(false)
            return
        }
        MobSDK.registerAppKey(appKey, appSecret: nil, privacyLevel: 2, forceHttps: true)
        MobSDK.uploadPrivacyPermissionStatus(true, privacyDataDelegate: privacy) { accepted in
            Task { @MainActor in completion(accepted) }
        }
    }

    func listen(_ changed: @escaping @MainActor () -> Void) {
        guard !listening, gate?.allowsPush == true else { return }
        listening = true
        self.changed = changed
        let name = Notification.Name.MobPushNetworkDidRegister
        NotificationCenter.default.addObserver(self, selector: #selector(registrationChanged), name: name, object: nil)
        guard let gate, gate.onConsentedForPush() else {
            disconnect()
            return
        }
    }

    @objc private nonisolated func registrationChanged() {
        Task { @MainActor [weak self] in self?.changed?() }
    }

    func register(_ token: Data) {
        MobPush.handleDidRegisterForRemoteNotifications(withDeviceToken: token)
    }

    func registrationID(_ completion: @escaping @MainActor (String?) -> Void) {
        MobPush.getRegistrationID { value, error in
            let result: String? = error == nil ? value : nil
            Task { @MainActor in completion(result) }
        }
    }

    func disconnect() {
        NotificationCenter.default.removeObserver(self, name: .MobPushNetworkDidRegister, object: nil)
        changed = nil
        guard listening else { return }
        listening = false
        MobPush.stop()
        MobPush.closeTCPConnection()
        UIApplication.shared.unregisterForRemoteNotifications()
    }
}

import Login
import MeCore
import Session

extension AppMe {
    /// 只在游客选择登录时取本机偏好。登录成功后再次核对会话、隐私及本机切换序号。
    func loginPreference() -> LoginPersonalization? {
        guard privacy.routerPrivacy == .consented, credentialsReadable(),
              client.isolatedSessionScope == nil else { return nil }
        let switchedAt = local.activePersonalizationChangedAt
        let revision = local.personalizationRevision
        return LoginPersonalization(off: local.personalizationOffNow,
                                    switchedAt: switchedAt) { [weak self] off, saved in
            guard let self, privacy.routerPrivacy == .consented, credentialsReadable(),
                  client.sessionGeneration == saved, client.isolatedSessionScope == SessionScope.full else { return }
            local.acceptAccountPreference(off: off, revision: revision)
        }
    }
}

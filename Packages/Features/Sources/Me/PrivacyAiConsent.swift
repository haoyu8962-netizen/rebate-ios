import SwiftUI

/// 隐私中心【撤回 AI 服务同意】一行的内容，由 App 经环境值给出；没给（或没同意过）就不显示。
public struct PrivacyAiConsent {
    public let title: String
    public let visible: Bool
    public let enabled: Bool
    /// 查询条件的标记；停在隐私中心时它变了要重新查。
    public let source: String
    public let refresh: () -> Void
    public let ask: () -> Void

    public init(title: String, visible: Bool, enabled: Bool, source: String,
                refresh: @escaping () -> Void, ask: @escaping () -> Void) {
        self.title = title
        self.visible = visible
        self.enabled = enabled
        self.source = source
        self.refresh = refresh
        self.ask = ask
    }
}

public extension EnvironmentValues {
    @Entry var privacyAiConsent: PrivacyAiConsent?
}

/// 单独一张卡、一行；点了只出确认框、不跳页，所以不画箭头。
struct PrivacyAiConsentCard: View {
    let consent: PrivacyAiConsent
    /// 撤回隐私同意进行中，整页其余操作都不可用。
    let locked: Bool

    var body: some View {
        MeGroup(style: .settings, probe: "privacy.aiConsent.card") {
            MeRow(title: consent.title, clickable: !locked, enabled: consent.enabled,
                  identifier: "privacy.aiConsent.withdraw", style: .settings, showsChevron: false,
                  probe: "privacy.aiConsent.row", action: consent.ask)
        }
    }
}

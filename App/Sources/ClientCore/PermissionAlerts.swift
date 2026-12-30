import ClientCore
import Generated
import SwiftUI

/// BR-ID-13。全屏大图出现时由它展示，主导航不能再垫一张。只消费打开时的编号。
struct PermissionAlerts: ViewModifier {
    @EnvironmentObject private var permissions: AppPermissions
    @State private var previewID = UUID()
    var inPreview = false

    private var surface: UUID? {
        inPreview ? previewID : nil
    }

    func body(content: Content) -> some View {
        let visible = permissions.previewID == surface
        let purpose = visible ? permissions.rationale : nil
        let guide = visible ? permissions.settingsGuide : nil
        return content
            .allowsHitTesting(purpose == nil && guide == nil)
            .accessibilityHidden(purpose != nil || guide != nil)
            .alert(label(purpose?.purposeKey), isPresented: showing(purpose?.id, cancel: permissions.cancelRationale),
                   presenting: purpose) { prompt in
                // 用途说明只有【继续】，不冒充系统的允许 / 拒绝。
                Button { permissions.continueFromRationale(prompt.id) } label: { label(prompt.continueKey) }
            }
            .alert(label(guide?.messageKey), isPresented: showing(guide?.id, cancel: permissions.dismissSettingsGuide),
                   presenting: guide) { prompt in
                Button(role: .cancel) { permissions.dismissSettingsGuide(prompt.id) } label: {
                    Text(verbatim: PermissionDraftTexts.cancel)
                }
                Button { permissions.openSettings(prompt.id) } label: { label(prompt.buttonKey) }
            }
            .onAppear {
                if inPreview {
                    permissions.showPreview(previewID)
                }
            }
            .onDisappear { permissions.leave(surface) }
    }

    private func label(_ key: String?) -> Text {
        Text(verbatim: key.flatMap { DefaultTexts.text($0) } ?? "")
    }

    /// 系统可能先写回 false 再调用按钮。延后一轮，只取消未被原按钮消费的同一条提示。
    private func showing(_ id: UUID?, cancel: @escaping (UUID) -> Void) -> Binding<Bool> {
        Binding(get: { id != nil }, set: { shown in
            guard !shown, let id else { return }
            Task { @MainActor in cancel(id) }
        })
    }
}

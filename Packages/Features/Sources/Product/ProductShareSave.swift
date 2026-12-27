import DesignSystem
import SwiftUI
import Trade

/// 只在明确点击时把此刻显示的图片交给相册。选图顺序、预览位置和文案不受写入结果影响。
struct ProductShareSave: View {
    let config: ProductSharePageConfig
    let preview: Int?
    @ObservedObject private var controller: ShareController
    @ObservedObject private var store: ShareImageStore
    @ObservedObject private var album: ShareAlbum

    init(config: ProductSharePageConfig, preview: Int? = nil) {
        self.config = config
        self.preview = preview
        controller = config.controller
        store = config.controller.images
        album = config.controller.album
    }

    private var selected: [Int] {
        preview.map { [$0] } ?? controller.selection.order
    }

    private var enabled: Bool {
        album.save != nil && !album.saving && controller.canAct && controller.handoff == nil
            && !selected.isEmpty && selected.allSatisfy(store.isLoaded)
    }

    var body: some View {
        let key = preview == nil ? "share.save_images" : "image_viewer.save_one"
        CouliButton(
            config.texts.text(album.saving ? "share.saving" : key), kind: preview == nil ? .secondary : .primary,
            isLoading: album.saving, isEnabled: enabled, fillsWidth: true, mutedWhenDisabled: true,
            action: save
        )
        .accessibilityIdentifier(preview == nil ? "share.save" : "share.preview.save")
    }

    private func save() {
        guard enabled else { return }
        let images = selected.compactMap(store.data)
        guard images.count == selected.count else { return }
        config.toast = nil
        album.start(images, single: preview != nil, isCurrent: { [weak controller] in
            controller?.sessionCurrent == true
        }, notify: { [weak config] key, args in
            guard let config else { return }
            config.toast = Self.feedback(
                key,
                message: config.texts.format(key, args),
                guide: config.showingPhotoGuide()
            )
        })
    }

    static func feedback(_ key: String, message: String, guide: Bool) -> CouliToastMessage? {
        switch key {
        case "share.saved":
            CouliToastMessage(message, icon: .success)
        case "share.save_images.failed":
            guide ? nil : CouliToastMessage(message, icon: .warning)
        case "share.save_images.partial":
            CouliToastMessage(message, icon: .warning)
        default:
            CouliToastMessage(message, icon: .info)
        }
    }
}

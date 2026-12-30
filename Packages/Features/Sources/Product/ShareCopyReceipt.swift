import Combine
import DesignSystem
import Foundation
import ProductSearch
import Trade

public enum ShareWechatStatus {
    case disabled, notInstalled, installed, unknown

    var mayOpen: Bool {
        self == .installed || self == .unknown
    }

    var messageKey: String {
        switch self {
        case .disabled: "share.copy.confirmed"
        case .notInstalled: "share.wechat_unavailable"
        case .installed, .unknown: ProductShareKeys.copied
        }
    }
}

/// 仅保存本次写入的值，不回读剪贴板，也不把文案传给打开应用的接口。
public struct ShareCopyReceipt: Identifiable {
    public let id: UUID
    public let text: String
    public let offersWechat: Bool
    public let messageKey: String
    let fullText: Bool
    let titleKey: String
}

extension ProductSharePageConfig {
    /// 在首次变动时就结束这一次确认。取消编辑、收起预览或改回相同文案都不能复用旧按钮。
    func observeCopyLifetime() {
        copyLifetime = Publishers.MergeMany(
            changed(controller.$phase), changed(controller.$copy), changed(controller.$editing),
            changed(controller.$handoff), changed(controller.$previewIndex), changed(controller.$pendingOverwrite),
            changed(controller.album.$saving)
        ).sink { [weak self] _ in
            guard let self, copyReceipt != nil || copyBusy || copyWarningID != nil else { return }
            invalidateCopy()
        }
    }

    private func changed(_ values: Published<some Any>.Publisher) -> AnyPublisher<Void, Never> {
        values.dropFirst().map { _ in () }.eraseToAnyPublisher()
    }

    var canCopy: Bool {
        controller.canAct && controller.handoff == nil && !controller.album.saving
            && controller.previewIndex == nil && controller.pendingOverwrite == nil && copyContextCurrent()
    }

    private func valid(_ id: UUID, text: String, fullText: Bool) -> Bool {
        canCopy && (fullText ? controller.text : controller.code) == text && copyRevision == id
    }

    var visibleCopy: ShareCopyReceipt? {
        guard let receipt = copyReceipt,
              valid(receipt.id, text: receipt.text, fullText: receipt.fullText) else { return nil }
        return receipt
    }

    func copy(fullText: Bool) {
        guard !copyBusy else { return }
        copyBusy = true
        defer { copyBusy = false }
        invalidateCopy()
        guard canCopy else { return }
        let id = copyRevision
        var written = ""
        let success = controller.copyToClipboard(fullText: fullText) { text in
            guard valid(id, text: text, fullText: fullText) else { return false }
            written = text
            return onCopy(text)
        }
        guard valid(id, text: written, fullText: fullText) else { return }
        guard success else {
            warn("share.copy.failed")
            return
        }
        let status = wechatStatus()
        guard valid(id, text: written, fullText: fullText) else { return }
        let codeKey = controller.materials?.tpwd == nil ? ProductShareKeys.copyLinkOnly : ProductShareKeys.copyTpwdOnly
        copyReceipt = ShareCopyReceipt(id: id, text: written, offersWechat: status.mayOpen,
                                       messageKey: status.messageKey, fullText: fullText,
                                       titleKey: fullText ? ProductShareKeys.copyText : codeKey)
    }

    /// 先消费当前确认，再检查运行态和 SDK。打开失败仍保留已复制的值，必须由用户手动粘贴。
    public func openWechat(_ id: UUID) {
        guard !copyBusy, let receipt = copyReceipt, receipt.id == id else { return }
        copyBusy = true
        defer { copyBusy = false }
        copyReceipt = nil
        guard receipt.offersWechat, valid(id, text: receipt.text, fullText: receipt.fullText) else { return }
        let status = wechatStatus()
        guard valid(id, text: receipt.text, fullText: receipt.fullText) else { return }
        guard status.mayOpen else {
            warn(status == .notInstalled ? status.messageKey : "share.wechat_open_failed")
            return
        }
        openingWechatID = id
        defer { openingWechatID = nil }
        if !onOpenWechat(), valid(id, text: receipt.text, fullText: receipt.fullText) {
            warn("share.wechat_open_failed")
        }
    }

    /// 仅在用户点击触发的那一次同步回调中可领取。接线检查安装状态后、切换应用前必须再次调用 isCurrent。
    public func performWechatLaunch(_ body: (_ isCurrent: () -> Bool) -> Bool) -> Bool {
        guard let id = openingWechatID else { return false }
        openingWechatID = nil
        func current() -> Bool {
            copyBusy && canCopy && copyRevision == id
        }
        guard current() else { return false }
        return body(current)
    }

    public func dismissCopy(_ id: UUID) {
        guard copyRevision == id, copyBusy || copyReceipt?.id == id else { return }
        invalidateCopy()
    }

    public func invalidateCopy() {
        copyRevision = UUID()
        openingWechatID = nil
        if copyReceipt != nil {
            copyReceipt = nil
        }
        if let copyWarningID, toast?.id == copyWarningID {
            toast = nil
        }
        copyWarningID = nil
        // 即使没有已显示的确认，回到前台和版本结论变化也需重算按钮状态。
        objectWillChange.send()
    }

    private func warn(_ key: String) {
        let warning = CouliToastMessage(texts.text(key), icon: .warning)
        copyWarningID = warning.id
        toast = warning
    }
}

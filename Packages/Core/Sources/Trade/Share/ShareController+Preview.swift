import Foundation

/// 预览和交接共用相同的分享材料，换号后连第一帧的读取也不再返回旧文案。
public extension ShareController {
    /// 当前完整文案（复制文案、系统分享用；编辑期间是编辑前的那份）。
    var text: String {
        guard ownerMatches, let materials, let copy else { return "" }
        return copy.text(materials, fallbackBasis: fallbackBasis(materials.hasCoupon))
    }

    /// 末尾固定的几行（编辑时显示在锁定区）。
    var tailLines: [String] {
        guard ownerMatches, let materials, let copy else { return [] }
        return copy.tailLines(materials, fallbackBasis: fallbackBasis(materials.hasCoupon))
    }

    /// 【只复制淘口令 / 只复制链接】与口令卡【复制】的内容：淘宝口令，没有口令时是分享短链。
    var code: String {
        guard ownerMatches, let materials else { return "" }
        return materials.tpwd ?? materials.shareUrl
    }

    /// 复制、分享可用（已生成、不在编辑）。
    var canAct: Bool {
        phase == .ready && !editing && !hasDraft && pendingOverwrite == nil && ownerMatches
    }

    /// 草稿未应用时预览仍使用上一次确认的文字。交给系统面板则必须通过 canAct。
    var recipientPreview: RecipientContent? {
        guard phase == .ready, materials != nil, ownerMatches else { return nil }
        return RecipientContent(text: text, selection: selection)
    }

    var recipient: RecipientContent? {
        guard canAct, materials != nil else { return nil }
        return RecipientContent(text: text, selection: selection)
    }
}

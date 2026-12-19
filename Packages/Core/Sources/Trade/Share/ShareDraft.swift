import Foundation

/// 选图（APP-13s F5，未定稿的推荐默认，集中在这里便于改口）：交给系统的图片顺序 = 勾选先后；取消某张后，后面的序号前移；
/// 【全选】按网格顺序把还没选的补到末尾。网格与大图预览读同一份。
public struct ShareSelection: Equatable, Sendable {
    /// 已选素材的格号，按勾选先后。
    public private(set) var order: [Int] = []
    /// 素材总数。
    public let count: Int

    public init(count: Int) {
        self.count = count
    }

    public var isEmpty: Bool {
        order.isEmpty
    }

    public func contains(_ index: Int) -> Bool {
        order.contains(index)
    }

    /// 该格的分享序号（1 起）；没选为 nil。
    public func number(of index: Int) -> Int? {
        order.firstIndex(of: index).map { $0 + 1 }
    }

    /// 勾选 / 取消一格（越界不处理）。
    public mutating func toggle(_ index: Int) {
        guard index >= 0, index < count else { return }
        if let position = order.firstIndex(of: index) {
            order.remove(at: position)
        } else {
            order.append(index)
        }
    }

    /// 只调整已选图片顺序。预览和实际交给系统的图片读取同一份顺序。
    public mutating func move(_ index: Int, by offset: Int) {
        guard offset == 1 || offset == -1, let position = order.firstIndex(of: index),
              order.indices.contains(position + offset) else { return }
        order.swapAt(position, position + offset)
    }

    /// 全选：按网格顺序把 `selectable` 里还没选的补到末尾，已选的次序不变。
    public mutating func selectAll(selectable: (Int) -> Bool = { _ in true }) {
        for index in 0..<count where !order.contains(index) && selectable(index) {
            order.append(index)
        }
    }
}

/// 分享文案（BR-TEXT-20 细则「分享页文案」；ProductShare-v2 / Edit / Edited / EditOverwriteConfirm）：勾选的可选段按声明顺序逐行
/// 拼成「可改部分」，末尾固定接口令 / 链接行与价格口径句（不能改、不能删）。手动编辑只改可改部分；编辑后再改勾选要先确认，
/// 确认才按勾选重新生成（丢掉编辑），取消则编辑与勾选都不变。
public struct ShareCopyDraft: Equatable, Sendable {
    /// 已勾选的可选段（不含固定段）。
    public private(set) var ticked: Set<ShareCopyPart>
    /// 手动编辑后的可改部分；nil = 未编辑（按勾选生成）。
    public private(set) var editedHead: String?

    public init(materials: ShareMaterials) {
        ticked = materials.includeDefault.filter { !$0.isFixed }
        editedHead = nil
    }

    public var isEdited: Bool {
        editedHead != nil
    }

    /// 按勾选生成的可改部分。
    public func composedHead(_ materials: ShareMaterials) -> String {
        materials.optionalParts.filter { ticked.contains($0) }.compactMap { materials.parts[$0] }
            .joined(separator: "\n")
    }

    /// 当前的可改部分（编辑过用编辑的）。
    public func head(_ materials: ShareMaterials) -> String {
        editedHead ?? composedHead(materials)
    }

    /// 末尾固定的几行：口令 / 链接行 + 价格口径句（`basis` 为 nil 时用 `fallbackBasis`）。
    public func tailLines(_ materials: ShareMaterials, fallbackBasis: String) -> [String] {
        let fixed = materials.fixedParts.compactMap { materials.parts[$0] }
        let basis = materials.basisLine ?? fallbackBasis
        return fixed + (basis.isEmpty ? [] : [basis])
    }

    /// 完整文案（复制文案、系统分享用这一份）。
    public func text(_ materials: ShareMaterials, fallbackBasis: String) -> String {
        let head = head(materials)
        return ((head.isEmpty ? [] : [head]) + tailLines(materials, fallbackBasis: fallbackBasis))
            .joined(separator: "\n")
    }

    /// 改一段的勾选（固定段与没返回的段不处理）。调用方先确认过「编辑后改勾选」的覆盖。
    mutating func toggle(_ part: ShareCopyPart, in materials: ShareMaterials) {
        guard !part.isFixed, materials.parts[part] != nil else { return }
        if ticked.contains(part) {
            ticked.remove(part)
        } else {
            ticked.insert(part)
        }
    }

    /// 写入编辑结果：与按勾选生成的完全相同时按未编辑处理。
    mutating func commitEdit(_ text: String, in materials: ShareMaterials) {
        editedHead = text == composedHead(materials) ? nil : text
    }

    /// 丢掉编辑（确认覆盖时）。
    mutating func dropEdit() {
        editedHead = nil
    }
}

/// 交给好友的公开内容只包含最终文案和本地已选图片顺序。无个人报价、账户和收益字段。
public struct RecipientContent: Equatable, Sendable {
    public let text: String
    public let order: [Int]

    init(text: String, selection: ShareSelection) {
        self.text = text
        order = selection.order
    }
}

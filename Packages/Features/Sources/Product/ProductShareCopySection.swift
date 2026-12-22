import DesignSystem
import ProductSearch
import SwiftUI
import Trade

/// 分享文案（ShareCopyEditor；ProductShare-v2 / Edit / Edited）：标题行（「分享文案」+ 已编辑 / 编辑中标签 +【编辑】或【取消】【完成】）→
/// 文案框（编辑时：可改部分的输入框 + 锁定的口令 / 链接行与口径句）→「文案包含」勾选（固定段勾上且不可改；编辑中全部不可改）→ 说明。
struct ShareCopySection: View {
    let config: ProductSharePageConfig
    @ObservedObject var controller: ShareController
    let materials: ShareMaterials
    @FocusState private var editorFocused: Bool

    private var texts: SearchTexts {
        config.texts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            header
            if controller.editing {
                editor
            } else {
                preview
            }
            Text(verbatim: texts.text(ProductShareKeys.includeTitle))
                .couliFont(.caption)
                .foregroundColor(CouliColor.textSecondary)
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: CouliSpacing.s2, alignment: .leading),
                          GridItem(.flexible(), spacing: CouliSpacing.s2, alignment: .leading)],
                alignment: .leading, spacing: 0
            ) {
                ForEach(materials.optionalParts + materials.fixedParts, id: \.self) { part in
                    toggle(part)
                }
            }
            if controller.editing {
                note(texts.text(ProductShareKeys.editingTicksNote))
            }
            note(texts.text(ProductShareKeys.copyNote))
        }
        .couliCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("share.copy")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: CouliSpacing.s2) {
            Text(verbatim: texts.text(ProductShareKeys.copyTitle))
                .couliFont(.body, weight: .couliSemibold)
                .foregroundColor(CouliColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if controller.editing {
                CouliTag(texts.text(ProductShareKeys.editing))
            } else if controller.copy?.isEdited == true {
                CouliTag(texts.text(ProductShareKeys.edited))
                    .accessibilityIdentifier("share.copy.editedTag")
            }
            Spacer(minLength: CouliSpacing.s2)
            if controller.editing {
                CouliButton(texts.text(ProductShareKeys.cancel), kind: .text, size: .compact) {
                    controller.cancelEdit()
                }
                .accessibilityIdentifier("share.copy.cancel")
                CouliButton(texts.text(ProductShareKeys.done), size: .compact) {
                    controller.finishEdit()
                }
                .accessibilityIdentifier("share.copy.done")
            } else {
                CouliButton(texts.text(ProductShareKeys.edit), kind: .text, size: .compact) {
                    controller.beginEdit()
                    editorFocused = true
                }
                .accessibilityIdentifier("share.copy.edit")
            }
        }
    }

    /// 文案框（非编辑）：完整文案（含固定末尾），可长按选择。
    private var preview: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            Text(verbatim: controller.text)
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(CouliSpacing.s3)
                .background(
                    RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous)
                        .fill(CouliColor.backgroundMuted)
                )
                .accessibilityIdentifier("share.copy.text")
            if controller.copy?.isEdited == true {
                note(texts.text(ProductShareKeys.editedNote))
            }
        }
    }

    /// 编辑中：可改部分的输入框 + 锁定区（口令 / 链接行与口径句）。
    private var editor: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            TextEditor(text: $controller.editBuffer)
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textPrimary)
                .scrollContentBackground(.hidden)
                .focused($editorFocused)
                .frame(minHeight: CouliSpacing.s16 * 2)
                .padding(CouliSpacing.s2)
                .background(
                    RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous)
                        .fill(CouliColor.backgroundSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous)
                        .strokeBorder(CouliColor.borderActive, lineWidth: 2)
                )
                .accessibilityLabel(Text(verbatim: texts.text(ProductShareKeys.copyTitle)))
                .accessibilityIdentifier("share.copy.editor")
            HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s2) {
                Image(systemName: "lock")
                    .font(.system(size: CouliComponentMetric.iconSmall))
                    .foregroundColor(CouliColor.textSecondary)
                    .accessibilityHidden(true)
                Text(verbatim: controller.tailLines.joined(separator: "\n"))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(CouliSpacing.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous).fill(CouliColor.backgroundMuted)
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("share.copy.locked")
            note(texts.format(ProductShareKeys.lockedNote, ["fixed": fixedName]))
        }
    }

    /// 固定段的名字（锁定说明里用：淘宝「下单口令」，其余「下单链接」）。
    private var fixedName: String {
        materials.fixedParts.map { texts.text(ProductShareKeys.include($0, hasCoupon: materials.hasCoupon)) }
            .joined(separator: PriceTerms.separator)
    }

    private func toggle(_ part: ShareCopyPart) -> some View {
        let name = texts.text(ProductShareKeys.include(part, hasCoupon: materials.hasCoupon))
        let label = part.isFixed ? texts.format(ProductShareKeys.required, ["label": name]) : name
        let ticked = part.isFixed || controller.copy?.ticked.contains(part) == true
        return Toggle(isOn: Binding(get: { ticked }, set: { _ in controller.requestToggle(part) })) {
            Text(verbatim: label)
        }
        .toggleStyle(ShareCheckToggleStyle())
        .disabled(part.isFixed || controller.editing)
        .accessibilityIdentifier("share.include.\(part.rawValue)")
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .couliFont(.caption)
            .foregroundColor(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

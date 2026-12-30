import DesignSystem
import ProductSearch
import SwiftUI
import Trade

/// 分享页只展示已确认文字；收起编辑器后可继续选图和预览。
struct ShareCopySection: View {
    let config: ProductSharePageConfig
    @ObservedObject var controller: ShareController
    let materials: ShareMaterials
    let editFocus: AccessibilityFocusState<Bool>.Binding

    private var texts: SearchTexts {
        config.texts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            header
            if controller.hasDraft {
                Text(verbatim: texts.text(ProductShareKeys.draft))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.brandEmphasis)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("share.copy.draft")
            }
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                ForEach(materials.optionalParts + materials.fixedParts, id: \.self) { part in
                    toggle(part)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: texts.text(ProductShareKeys.includeTitle)))
            preview
            if controller.copy?.isEdited == true {
                note(texts.text(ProductShareKeys.editedNote))
            }
            note(texts.text(ProductShareKeys.copyNote))
        }
        .couliCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("share.copy")
    }

    private var header: some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
            Text(verbatim: texts.text(ProductShareKeys.copyTitle))
                .couliFont(.body, weight: .couliSemibold)
                .foregroundColor(CouliColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if controller.copy?.isEdited == true {
                CouliTag(texts.text(ProductShareKeys.edited))
                    .accessibilityIdentifier("share.copy.editedTag")
            }
            CouliButton(texts.text(controller.hasDraft ? ProductShareKeys.resume : ProductShareKeys.edit),
                        kind: .text, size: .compact) {
                controller.beginEdit()
            }
            .accessibilityIdentifier("share.copy.edit")
            .accessibilityFocused(editFocus)
            .couliFlowPushTrailing()
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            if let head = controller.copy?.head(materials), !head.isEmpty {
                Text(verbatim: head)
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textPrimary)
            }
            Text(verbatim: controller.tailLines.joined(separator: "\n"))
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
                .accessibilityIdentifier("share.code")
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(CouliSpacing.s3)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous)
                .fill(CouliColor.backgroundMuted)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: controller.text))
        .accessibilityIdentifier("share.copy.text")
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

/// 完成始终位于系统工具栏。关闭、键盘 Esc、读屏退出和下滑共用保留草稿路径。
struct ShareCopyEditorSheet: View {
    let texts: SearchTexts
    @ObservedObject var controller: ShareController
    let materials: ShareMaterials
    @FocusState private var editorFocused: Bool
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                    TextEditor(text: $controller.editBuffer)
                        .couliFont(.body)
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
                        .accessibilityLabel(Text(verbatim: texts.text(ProductShareKeys.editor)))
                        .accessibilityIdentifier("share.copy.editor")
                    locked
                    Text(verbatim: texts.format(ProductShareKeys.lockedNote, ["fixed": fixedName]))
                        .couliFont(.caption)
                        .foregroundColor(CouliColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    CouliButton(texts.text(controller.hasDraft ? ProductShareKeys.discard : ProductShareKeys.cancel),
                                kind: .secondary, fillsWidth: true) {
                        controller.cancelEdit()
                    }
                    .accessibilityIdentifier("share.copy.cancel")
                }
                .padding(CouliSpacing.s4)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(CouliColor.backgroundCanvas.ignoresSafeArea())
            .navigationTitle(Text(verbatim: texts.text(ProductShareKeys.editor)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { controller.pauseEdit() } label: {
                        Image(systemName: "xmark")
                    }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(Text(verbatim: texts.text(ProductShareKeys.previewClose)))
                    .accessibilityIdentifier("share.copy.close")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { controller.finishEdit() } label: {
                        Text(verbatim: texts.text(ProductShareKeys.done))
                    }
                    .accessibilityIdentifier("share.copy.done")
                }
            }
        }
        .tint(CouliColor.brandEmphasis)
        .accessibilityAction(.escape) { controller.pauseEdit() }
        .presentationDetents(size.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .task { editorFocused = true }
    }

    private var locked: some View {
        HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s2) {
            Image(systemName: "lock")
                .accessibilityHidden(true)
            Text(verbatim: controller.tailLines.joined(separator: "\n"))
                .fixedSize(horizontal: false, vertical: true)
        }
        .couliFont(.footnote)
        .foregroundColor(CouliColor.textSecondary)
        .padding(CouliSpacing.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous).fill(CouliColor.backgroundMuted)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("share.copy.locked")
    }

    private var fixedName: String {
        materials.fixedParts.map { texts.text(ProductShareKeys.include($0, hasCoupon: materials.hasCoupon)) }
            .joined(separator: PriceTerms.separator)
    }
}

import DesignSystem
import ProductSearch
import SwiftUI

/// 半屏仅编辑本次商品问题；不会发起购买、授权或重新转链。
struct ProductFeedbackSheet: View {
    @ObservedObject var controller: ProductFeedbackController
    let texts: SearchTexts

    @Environment(\.dynamicTypeSize) private var size
    @FocusState private var editing: Bool
    @AccessibilityFocusState private var errorFocused: Bool

    private var sending: Bool {
        controller.state == .submitting
    }

    private var error: SearchResultView? {
        guard case let .failed(value) = controller.state else { return nil }
        return value
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: CouliSpacing.s4) {
                        reasons
                        explanation
                        actions
                    }
                    .frame(maxWidth: ProductLayout.maxContentWidth, alignment: .leading)
                    .padding(CouliSpacing.s4)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: error) { issue in
                    guard issue != nil else { return }
                    proxy.scrollTo("product.feedback.actions", anchor: .bottom)
                    errorFocused = true
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("product.feedback.sheet")
            .couliProbe("product.feedback.sheet", role: "sheet")
            .navigationTitle(Text(verbatim: texts.text("feedback.title")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: controller.close) {
                        Image(systemName: "xmark")
                            .couliHitTarget()
                    }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(Text(verbatim: texts.text("search.filter.sheet.close")))
                    .accessibilityIdentifier("product.feedback.close")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button {
                        editing = false
                    } label: {
                        Text(verbatim: texts.text("feedback.note.done"))
                            .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                    }
                    .accessibilityIdentifier("product.feedback.done")
                }
            }
        }
        .tint(CouliColor.brandEmphasis)
        .accessibilityAction(.escape) { controller.close() }
        .presentationDetents(size.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var reasons: some View {
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: CouliSpacing.s2),
                            count: size.isAccessibilitySize ? 1 : 2)
        return VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            heading("feedback.reason.label")
            LazyVGrid(columns: columns, spacing: CouliSpacing.s2) {
                ForEach(ProductFeedbackReason.allCases, id: \.rawValue) { reason in
                    option(reason)
                }
            }
            .disabled(sending)
        }
    }

    private func option(_ value: ProductFeedbackReason) -> some View {
        let selected = controller.reason == value
        let title = texts.text("feedback.reason." + value.rawValue)
        let identifier = "product.feedback.reason." + value.rawValue
        return Button {
            controller.select(value)
        } label: {
            HStack(spacing: CouliSpacing.s1) {
                CouliCheckGlyph(checked: selected)
                Text(verbatim: title)
                    .couliFont(.body, weight: selected ? .couliSemibold : .regular)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(selected ? CouliColor.brandEmphasis : CouliColor.textPrimary)
            .padding(.horizontal, CouliSpacing.s2)
            .padding(.vertical, CouliSpacing.s1)
            .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
            .background(selected ? CouliColor.brandSubtle : CouliColor.backgroundSurface)
            .clipShape(RoundedRectangle(cornerRadius: CouliRadius.small))
            .overlay {
                RoundedRectangle(cornerRadius: CouliRadius.small)
                    .strokeBorder(selected ? CouliColor.borderActive : CouliColor.borderControl)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
        .couliProbe(identifier, role: "hit")
    }

    private func heading(_ key: String) -> some View {
        Text(verbatim: texts.text(key))
            .couliFont(.body, weight: .couliSemibold)
            .foregroundStyle(CouliColor.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var explanation: some View {
        let prompt = texts.text("feedback.note.placeholder")
        let count = texts.format("feedback.note.count", ["count": String(controller.noteCount)])
        return VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            heading("feedback.note.label")
            TextField(
                "", text: Binding(get: { controller.note }, set: controller.setNote),
                prompt: Text(verbatim: prompt), axis: .vertical
            )
            .lineLimit(3...6)
            .couliFont(.body)
            .foregroundStyle(CouliColor.textPrimary)
            .focused($editing)
            .disabled(sending)
            .privacySensitive()
            .padding(CouliSpacing.s3)
            .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum * 2, alignment: .topLeading)
            .background(CouliColor.backgroundSurface, in: RoundedRectangle(cornerRadius: CouliRadius.small))
            .overlay {
                RoundedRectangle(cornerRadius: CouliRadius.small)
                    .strokeBorder(editing ? CouliColor.borderActive : CouliColor.borderControl,
                                  lineWidth: editing ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .accessibilityLabel(Text(verbatim: texts.text("feedback.note.label")))
            .accessibilityHint(Text(verbatim: prompt))
            .accessibilityIdentifier("product.feedback.note")
            .couliProbe("product.feedback.note", role: "input")
            if controller.noteWasLimited {
                let limit = texts.text("feedback.note.limit")
                Text(verbatim: limit)
                    .couliFont(.footnote)
                    .foregroundStyle(CouliColor.statusWarningText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("product.feedback.limit")
                    .onAppear { CouliStatusAnnouncer.polite(limit) }
            }
            Text(verbatim: count)
                .couliFont(.footnote)
                .monospacedDigit()
                .foregroundStyle(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("product.feedback.count")
        }
    }

    private var actions: some View {
        let title = error == nil ? texts.text("feedback.submit") : texts.text("state.retry")
        return VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            if let error {
                Text(verbatim: SearchErrorText.text(error, texts: texts, currentPlatform: controller.platform))
                    .couliFont(.footnote)
                    .foregroundStyle(CouliColor.statusErrorText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityFocused($errorFocused)
                    .accessibilityIdentifier("product.feedback.error")
            }
            CouliButton(
                title, isLoading: sending, isEnabled: controller.canSubmit, fillsWidth: true,
                accessibilityLabel: sending ? texts.text("state.loading") : title
            ) {
                editing = false
                controller.submit()
            }
            .accessibilityIdentifier("product.feedback.submit")
            .couliProbe("product.feedback.submit", role: "hit")
        }
        .id("product.feedback.actions")
    }
}

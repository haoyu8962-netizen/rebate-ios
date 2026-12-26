import DesignSystem
import ProductSearch
import SwiftUI

struct ProductFeedbackEntry: View {
    @ObservedObject var controller: ProductFeedbackController
    let texts: SearchTexts
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        if controller.visible {
            Button {
                controller.open()
            } label: {
                CouliFlowLayout(horizontalSpacing: CouliSpacing.s1, verticalSpacing: CouliSpacing.s1) {
                    Text(verbatim: texts.text("feedback.entry.question")).foregroundColor(CouliColor.textSecondary)
                    Text(verbatim: texts.text("feedback.entry.action")).foregroundColor(CouliColor.textLink)
                }
                .couliFont(.footnote)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
                .contentShape(Rectangle())
            }
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.button))
            .accessibilityLabel(Text(verbatim: texts.text("feedback.entry.question") + texts
                    .text("feedback.entry.action")))
            .accessibilityIdentifier("product.feedback")
            .accessibilityFocused($focused)
            .sheet(isPresented: Binding(
                get: { controller.presented }, set: {
                    if !$0 {
                        controller.dismiss()
                    }
                }
            ), onDismiss: { focused = true }, content: {
                ProductFeedbackSheet(controller: controller, texts: texts)
            })
        }
    }
}

private struct ProductFeedbackSheet: View {
    @ObservedObject var controller: ProductFeedbackController
    let texts: SearchTexts
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var writing: Bool

    private var working: Bool {
        controller.phase == .sending || controller.phase == .refreshing
    }

    var body: some View {
        CouliSheet(
            title: texts.text("feedback.title"), closeLabel: texts.text("feedback.close"),
            closeID: "feedback.close", alwaysScrollBody: true, onClose: controller.dismiss
        ) {
            reasons
            note
            status
        } actions: {
            if controller.phase == .refreshFailed {
                CouliButton(texts.text("feedback.refresh"), isEnabled: !controller.retryBlocked, fillsWidth: true) {
                    controller.retryRefresh()
                }
                .accessibilityIdentifier("feedback.refresh")
            } else {
                CouliButton(texts.text("feedback.submit"), isLoading: working,
                            isEnabled: controller.canSubmit, fillsWidth: true) {
                    writing = false
                    controller.submit()
                }
                .accessibilityIdentifier("feedback.submit")
            }
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.fraction(0.62), .large])
        .presentationDragIndicator(.hidden)
    }

    private var reasons: some View {
        let column = GridItem(.flexible(), spacing: CouliSpacing.s2)
        return LazyVGrid(columns: Array(repeating: column, count: typeSize.isAccessibilitySize ? 1 : 2),
                         spacing: CouliSpacing.s2) {
            ForEach(ProductFeedbackReason.allCases, id: \.rawValue) { value in
                reason(value)
            }
        }
        .disabled(controller.phase != .editing)
    }

    private func reason(_ value: ProductFeedbackReason) -> some View {
        let chosen = controller.reason == value
        let background = RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous)
        return Button {
            controller.select(value)
        } label: {
            HStack(spacing: CouliSpacing.s1) {
                if chosen {
                    CouliIconView(.check, size: CouliSpacing.s4).accessibilityHidden(true)
                }
                Text(verbatim: texts.text(value.textKey))
                    .couliFont(.body, weight: chosen ? .couliSemibold : .regular)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundColor(chosen ? CouliColor.brandEmphasis : CouliColor.textPrimary)
            .padding(.horizontal, CouliSpacing.s2)
            .padding(.vertical, CouliSpacing.s1)
            .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
            .background(background.fill(chosen ? CouliColor.brandSubtle : CouliColor.backgroundMuted))
            .contentShape(background)
        }
        .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier(value.textKey)
    }

    private var note: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s2) {
                Text(verbatim: texts.text("feedback.note.label"))
                    .couliFont(.body, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(verbatim: texts.format(
                    "feedback.note.count",
                    ["count": String(controller.note.unicodeScalars.count)]
                ))
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
                .monospacedDigit()
                .accessibilityIdentifier("feedback.count")
            }
            TextField(
                "", text: Binding(get: { controller.note }, set: { controller.edit($0) }),
                prompt: Text(verbatim: texts.text("feedback.note.placeholder")), axis: .vertical
            )
            .textFieldStyle(.plain)
            .couliFont(.body)
            .foregroundColor(CouliColor.textPrimary)
            .lineLimit(3...5)
            .padding(CouliSpacing.s3)
            .background(RoundedRectangle(cornerRadius: CouliRadius.small).fill(CouliColor.backgroundMuted))
            .focused($writing)
            .disabled(controller.phase != .editing)
            .accessibilityLabel(Text(verbatim: texts.text("feedback.note.label")))
            .accessibilityHint(Text(verbatim: texts.text("feedback.note.placeholder")))
            .accessibilityIdentifier("feedback.note")
        }
    }

    @ViewBuilder private var status: some View {
        if let error = controller.error {
            let message = SearchErrorText.text(error, texts: texts, currentPlatform: nil)
            Text(verbatim: message)
                .couliFont(.footnote)
                .foregroundColor(CouliColor.statusErrorText)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(PoliteStatusAnnouncer(active: true, text: message))
                .accessibilityIdentifier("feedback.error")
        } else if let updated = controller.replacement {
            let message = texts.format("feedback.updated", ["price": CouliFormat.money(fen: updated.finalPriceFen)])
            Text(verbatim: message)
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(PoliteStatusAnnouncer(active: true, text: message))
                .accessibilityIdentifier("feedback.updated")
        }
    }
}

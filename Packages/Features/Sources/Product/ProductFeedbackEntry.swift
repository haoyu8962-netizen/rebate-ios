import DesignSystem
import ProductSearch
import SwiftUI

/// 独立于价格走势的展开和加载状态。整行一个入口，系统半屏收起后还原读屏焦点。
public struct ProductFeedbackEntry: View {
    @ObservedObject private var controller: ProductFeedbackController
    private let product: [String: Any]
    private let texts: SearchTexts
    private let showsRebate: Bool
    private let onPresent: (Bool) -> Void
    @AccessibilityFocusState private var focused: Bool

    public init(
        controller: ProductFeedbackController, product: [String: Any], texts: SearchTexts,
        showsRebate: Bool = true, onPresent: @escaping (Bool) -> Void = { _ in }
    ) {
        self.controller = controller
        self.product = product
        self.texts = texts
        self.showsRebate = showsRebate
        self.onPresent = onPresent
    }

    public var body: some View {
        if controller.canOpen(product) {
            Button {
                focused = false
                controller.open(product, showsRebate: showsRebate)
                if controller.isPresented {
                    onPresent(true)
                }
            } label: {
                label
                    .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum, alignment: .leading)
                    .padding(.horizontal, CouliSpacing.s4)
                    .padding(.vertical, CouliSpacing.s1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.card))
            .background(CouliColor.backgroundSurface, in: RoundedRectangle(cornerRadius: CouliRadius.card))
            .accessibilityLabel(Text(verbatim: question + action))
            .accessibilityIdentifier("product.feedback.entry")
            .accessibilityFocused($focused)
            .couliProbe("product.feedback.entry", role: "hit")
            .sheet(isPresented: presented, onDismiss: {
                onPresent(false)
                focused = controller.canOpen(product)
            }, content: {
                ProductFeedbackSheet(controller: controller, texts: texts)
            })
        }
    }

    private var presented: Binding<Bool> {
        Binding(get: { controller.isPresented }, set: { show in
            if !show, controller.isPresented {
                controller.close()
            }
        })
    }

    private var question: String {
        texts.text("feedback.entry.question")
    }

    private var action: String {
        texts.text("feedback.entry.action")
    }

    private var label: some View {
        let lead = Text(verbatim: question)
            .couliFont(.body)
            .foregroundStyle(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        let link = HStack(spacing: CouliSpacing.s1) {
            Text(verbatim: action)
                .couliFont(.body, weight: .couliSemibold)
                .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.forward")
                .imageScale(.small)
                .accessibilityHidden(true)
        }
        .foregroundStyle(CouliColor.brandEmphasis)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: CouliSpacing.s2) {
                lead.fixedSize()
                Spacer(minLength: 0)
                link.fixedSize()
            }
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                lead
                link
            }
        }
        .multilineTextAlignment(.leading)
    }
}

/// 放在详情内容区顶部，不盖住系统栏和返回按钮。成功时草稿已经由控制器清空。
public struct ProductFeedbackNotice: View {
    @ObservedObject private var controller: ProductFeedbackController
    private let texts: SearchTexts

    public init(controller: ProductFeedbackController, texts: SearchTexts) {
        self.controller = controller
        self.texts = texts
    }

    public var body: some View {
        if controller.state == .sent {
            let message = texts.text("feedback.sent")
            Toast(message)
                .padding(.horizontal, CouliSpacing.s4)
                .padding(.top, CouliSpacing.s2)
                .allowsHitTesting(false)
                .accessibilityIdentifier("product.feedback.sent")
                .task {
                    guard controller.checkAccess() else { return }
                    CouliStatusAnnouncer.polite(message)
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, controller.state == .sent else { return }
                    controller.close()
                }
        }
    }
}

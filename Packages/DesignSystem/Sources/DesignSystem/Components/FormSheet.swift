import SwiftUI

/// 系统表单半屏。固定操作区独立于正文滚动，键盘升降、切换档位和显示错误时保留同一个输入框。
public struct CouliFormSheet<Content: View, Actions: View>: View {
    private let title: String
    private let closeLabel: String
    private let onClose: () -> Void
    private let content: Content
    private let actions: Actions
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(title: String, closeLabel: String, onClose: @escaping () -> Void,
                @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.closeLabel = closeLabel
        self.onClose = onClose
        self.content = content()
        self.actions = actions()
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: CouliSpacing.s4) {
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(CouliSpacing.s4)
                .accessibilityElement(children: .contain)
                .accessibilityAction(.escape, onClose)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                actions
                    .fixedSize(horizontal: false, vertical: true)
                    .background(CouliColor.backgroundSurface)
            }
            .background(CouliColor.backgroundSurface)
            .navigationTitle(Text(verbatim: title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onClose) {
                        CouliIconView(.close)
                            .foregroundColor(CouliColor.textPrimary)
                            .couliHitTarget()
                    }
                    .accessibilityLabel(Text(verbatim: closeLabel))
                }
            }
            .accessibilityAction(.escape, onClose)
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

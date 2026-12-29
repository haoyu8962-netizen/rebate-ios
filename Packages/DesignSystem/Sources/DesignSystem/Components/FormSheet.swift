import SwiftUI

/// 系统表单半屏。固定操作区独立于正文滚动，键盘升降、切换档位和显示错误时保留同一个输入框。
public struct CouliFormSheet<Content: View, Actions: View>: View {
    private let title: String
    private let closeLabel: String
    private let closeID: String?
    private let expand: Bool
    @State private var height: PresentationDetent
    private let animatesEscape: Bool
    private let onClose: () -> Void
    private let content: Content
    private let actions: Actions
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(title: String, closeLabel: String, closeID: String? = nil, expand: Bool = false,
                animatesEscape: Bool = true, onClose: @escaping () -> Void,
                @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.closeLabel = closeLabel
        self.closeID = closeID
        self.expand = expand
        _height = State(initialValue: expand ? .large : .medium)
        self.animatesEscape = animatesEscape
        self.onClose = onClose
        self.content = content()
        self.actions = actions()
    }

    private func escape() {
        guard !animatesEscape else { return onClose() }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, onClose)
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
                .accessibilityAction(.escape, escape)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                actions
                    .fixedSize(horizontal: false, vertical: true)
                    .background(CouliColor.backgroundSurface)
            }
            .background(CouliColor.backgroundSurface)
            .couliInlineTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onClose) {
                        CouliIconView(.close)
                            .foregroundColor(CouliColor.textPrimary)
                            .couliHitTarget()
                    }
                    .accessibilityLabel(Text(verbatim: closeLabel))
                    .modifier(SheetOptionalIdentifier(id: closeID))
                }
            }
            .accessibilityAction(.escape, escape)
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large],
                             selection: typeSize.isAccessibilitySize ? .constant(.large) : $height)
        .onChange(of: expand) { needed in
            if needed {
                height = .large
            }
        }
        .presentationDragIndicator(.visible)
    }
}

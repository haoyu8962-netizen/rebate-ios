import SwiftUI

/// 仅处理已通过键盘聚焦的建议按钮。输入框的上下键、回车和 Esc 始终先交给系统输入法。
struct SearchSuggestionKeys: ViewModifier {
    let words: [String]
    let index: Int
    let focused: FocusState<String?>.Binding
    let field: FocusState<Bool>.Binding
    let select: () -> Void
    let cancel: () -> Void
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content
                .focused(focused, equals: words[index])
                .onKeyPress(keys: [.upArrow, .downArrow, .return, .escape], phases: .down) { event in
                    guard enabled, !field.wrappedValue, focused.wrappedValue == words[index],
                          event.modifiers.subtracting(.numericPad).isEmpty else { return .ignored }
                    switch event.key {
                    case .upArrow:
                        if index == 0 {
                            focused.wrappedValue = nil
                            field.wrappedValue = true
                        } else {
                            focused.wrappedValue = words[index - 1]
                        }
                    case .downArrow:
                        focused.wrappedValue = words[min(index + 1, words.count - 1)]
                    case .escape:
                        focused.wrappedValue = nil
                        cancel()
                    case .return:
                        select()
                    default:
                        return .ignored
                    }
                    return .handled
                }
        } else {
            content
        }
    }
}

import SwiftUI

/// 有明确取消出口的系统二选一确认框。传入打开时的请求，避免旧按钮误操作新请求。
public struct CouliConfirmationText {
    let title: String
    let message: String?
    let cancel: String
    let confirm: String
    let destructive: Bool

    public init(title: String, message: String? = nil, cancel: String, confirm: String, destructive: Bool = true) {
        self.title = title
        self.message = message
        self.cancel = cancel
        self.confirm = confirm
        self.destructive = destructive
    }
}

public struct CouliConfirmation<Request: Equatable>: ViewModifier {
    private let request: Request?
    private let text: CouliConfirmationText?
    private let restore: AccessibilityFocusState<Bool>.Binding?
    private let cancel: (Request) -> Void
    private let confirm: (Request) -> Void

    public init(request: Request?, text: CouliConfirmationText,
                restore: AccessibilityFocusState<Bool>.Binding? = nil,
                cancel: @escaping (Request) -> Void, confirm: @escaping (Request) -> Void) {
        self.request = request
        self.text = request == nil ? nil : text
        self.restore = restore
        self.cancel = cancel
        self.confirm = confirm
    }

    /// 每次从同一条请求取文案及按钮角色。没有请求时不构造占位标题。
    public init(request: Request?, textFor render: (Request) -> CouliConfirmationText,
                restore: AccessibilityFocusState<Bool>.Binding? = nil,
                cancel: @escaping (Request) -> Void, confirm: @escaping (Request) -> Void) {
        self.request = request
        text = request.map(render)
        self.restore = restore
        self.cancel = cancel
        self.confirm = confirm
    }

    public func body(content: Content) -> some View {
        content
            .allowsHitTesting(request == nil)
            .accessibilityHidden(request != nil)
            .alert(Text(verbatim: text?.title ?? ""), isPresented: presentation, presenting: request) { current in
                if let text {
                    Button(role: .cancel) { cancel(current) } label: { Text(verbatim: text.cancel) }
                    Button(role: text.destructive ? .destructive : nil) { confirm(current) } label: {
                        Text(verbatim: text.confirm)
                    }
                }
            } message: { _ in
                if let message = text?.message {
                    Text(verbatim: message)
                }
            }
            .onChange(of: request) { value in
                if value == nil {
                    restore?.wrappedValue = true
                }
            }
    }

    /// 系统可能在按钮执行前先写回 false。仅把未由按钮消费的原请求当取消处理。
    private var presentation: Binding<Bool> {
        Binding(get: { request != nil }, set: { showing in
            guard !showing, let request else { return }
            Task { @MainActor in cancel(request) }
        })
    }
}

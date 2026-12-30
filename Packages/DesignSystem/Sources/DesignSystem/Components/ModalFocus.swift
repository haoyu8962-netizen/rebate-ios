/// 弹层的读屏焦点规则（adaptation-a11y-spec §4、§8）：打开时焦点进面板标题；关闭后回到打开它的触发控件。纯逻辑单独拿出来，便于单测；真正移焦点由 `ModalOverlayModifier` 做。
enum ModalFocus: Equatable {
    /// 刚打开：面板自己把焦点放到标题。
    case focusPanelTitle
    /// 刚关闭（按钮、遮罩、关闭键都走同一处）：把焦点还给触发控件。
    case restoreTrigger
    case none

    /// 打开后等面板挂上无障碍树再移焦点。
    static let titleFocusDelayNanos: UInt64 = 150_000_000
    /// 关闭动画（0.2 s）结束、底层解除 accessibilityHidden 后再还焦点。
    static let restoreDelayNanos: UInt64 = 300_000_000

    static func transition(wasPresented: Bool, isPresented: Bool) -> ModalFocus {
        switch (wasPresented, isPresented) {
        case (false, true): .focusPanelTitle
        case (true, false): .restoreTrigger
        default: .none
        }
    }
}

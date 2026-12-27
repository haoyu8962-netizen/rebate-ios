import SwiftUI

extension View {
    /// 钱包说明使用系统半屏，点关闭、下滑和旁白返回都只收起说明。系统转场完成后再还焦点。
    func walletExplanation(isPresented: Binding<Bool>, restoreFocusTo: AccessibilityFocusState<Bool>.Binding?,
                           @ViewBuilder content: @escaping () -> some View) -> some View {
        allowsHitTesting(!isPresented.wrappedValue)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(isPresented.wrappedValue)
            .sheet(isPresented: isPresented, onDismiss: {
                restoreFocusTo?.wrappedValue = true
            }, content: content)
    }
}

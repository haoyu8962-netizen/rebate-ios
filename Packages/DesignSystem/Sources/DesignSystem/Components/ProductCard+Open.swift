import SwiftUI

/// 每个内容区有独立的点击范围。整卡读屏和激活操作仍由 summaryElement 提供。
struct ProductCardOpenAction: ViewModifier {
    let open: (() -> Void)?

    func body(content: Content) -> some View {
        if let open {
            // 按压底色放在正文下方。图、标题和金额旁的说明与购买按钮不属于其子视图。
            Button(action: open) {
                content.contentShape(Rectangle())
            }
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
            .accessibilityHidden(true)
        } else {
            content
        }
    }
}

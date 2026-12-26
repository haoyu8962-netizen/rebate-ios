import SwiftUI

/// 每个内容区有独立的点击范围。整卡读屏和激活操作仍由 summaryElement 提供。
struct ProductCardOpenAction: ViewModifier {
    let open: (() -> Void)?

    func body(content: Content) -> some View {
        content.overlay {
            if let open {
                Button(action: open) {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
                .accessibilityHidden(true)
            }
        }
    }
}

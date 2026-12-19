import SwiftUI

/// 整卡可点的按钮样式（界面规则 ios.md §5）：按下轻微缩小并带过渡。
/// DesignSystem 的 `CouliPlainButtonStyle` 按下只在标签背后铺浅底，商品卡自带不透明底板（`couliCard`），铺在背后看不见，所以整卡另用这一种。
/// 不降透明度（禁用态由卡内各自的禁用样式负责）。
struct CardPressButtonStyle: ButtonStyle {
    /// 按下时的缩放比例（ios.md §5「缩放约 0.97」）。
    private static let pressedScale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? Self.pressedScale : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

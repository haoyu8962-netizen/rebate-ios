import SwiftUI
import UIKit

/// 6 个验证码格子的尺寸（共性 7）：格宽按可用宽度均分（320pt 宽也在一行内），格高随字号增高；数字字号随字号放大，
/// 但不超过格子容纳得下的大小。纯函数，单测覆盖 320pt × 100% / 200%。
public struct VerificationCodeLayout: Equatable, Sendable {
    public let cellWidth: CGFloat
    public let cellHeight: CGFloat
    public let fontSize: CGFloat
    public let spacing: CGFloat

    /// 设计稿：格宽 52、高 56、间距 12、数字 32（390 宽）。
    public static let designWidth: CGFloat = 52
    public static let designHeight: CGFloat = 56
    public static let designFont: CGFloat = 32
    public static let designSpacing = CouliSpacing.s3
    /// 数字到格边的最小留白（每侧）。
    static let inset = CouliSpacing.s1

    /// - availableWidth：格子行的可用宽度；0 或未测得时按设计稿。
    /// - scale：系统字号相对默认的倍数（1 = 默认，2 = 200%）。
    public static func compute(availableWidth: CGFloat, count: Int = 6,
                               scale: CGFloat) -> VerificationCodeLayout {
        let count = max(1, count)
        let gaps = CGFloat(count - 1)
        let width = availableWidth > 0
            ? availableWidth : designWidth * CGFloat(count) + designSpacing * gaps
        let spacing = min(designSpacing, max(inset, (width - designWidth * CGFloat(count)) / max(gaps, 1)))
        let cell = max(1, (width - spacing * gaps) / CGFloat(count))
        let wanted = designFont * max(scale, 1)
        // 数字宽约 0.62 字号（等宽数字）；格子放不下时封顶。
        let fits = (cell - inset * 2) / 0.62
        let font = max(CouliTextStyle.caption.baseSize, min(wanted, fits))
        let height = max(designHeight, font * 1.3 + inset * 2)
        return VerificationCodeLayout(cellWidth: cell, cellHeight: height, fontSize: font, spacing: spacing)
    }
}

/// 一次性验证码只有一个系统输入框，六格仅提供视觉边界。
/// 系统负责数字键盘、自动填充、选区和粘贴菜单。业务层负责过滤、限长与提交。
public struct VerificationCodeField: View {
    let label: String
    @Binding var text: String
    let focused: FocusState<Bool>.Binding
    let count: Int
    let hasError: Bool
    @State private var width: CGFloat = 0
    @ScaledMetric(relativeTo: .title) private var scaled = VerificationCodeLayout.designFont

    public init(_ label: String, text: Binding<String>, focused: FocusState<Bool>.Binding,
                count: Int = 6, hasError: Bool = false) {
        self.label = label
        _text = text
        self.focused = focused
        self.count = max(1, count)
        self.hasError = hasError
    }

    public var body: some View {
        let layout = VerificationCodeLayout.compute(availableWidth: width, count: count,
                                                    scale: scaled / VerificationCodeLayout.designFont)
        let font = UIFont.monospacedDigitSystemFont(ofSize: layout.fontSize, weight: .bold)
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        TextField(text: $text, prompt: Text(verbatim: "")) { Text(verbatim: label) }
            .textFieldStyle(.plain)
            .font(Font(font))
            // 用 tracking 保留字间距离。kerning 会在末位之后多留一段，失焦后末两位被省略号替代。
            .tracking(max(0, layout.cellWidth + layout.spacing - advance))
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
            .foregroundColor(CouliColor.textPrimary)
            .tint(CouliColor.brandEmphasis)
            .padding(.leading, max(0, (layout.cellWidth - advance) / 2))
            .frame(maxWidth: .infinity, minHeight: layout.cellHeight)
            .focused(focused)
            .accessibilityLabel(Text(verbatim: label))
            .background { cells(layout).accessibilityHidden(true) }
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: CodeRowWidthKey.self, value: proxy.size.width)
                }
            }
            .onPreferenceChange(CodeRowWidthKey.self) { width = $0 }
    }

    private func cells(_ layout: VerificationCodeLayout) -> some View {
        HStack(spacing: layout.spacing) {
            ForEach(0..<count, id: \.self) { index in
                let current = index == text.count && focused.wrappedValue
                let box = RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                box.fill(CouliColor.backgroundSurface)
                    .overlay {
                        box.strokeBorder(
                            current ? CouliColor
                                .focusRing : (hasError ? CouliColor.statusErrorText : CouliColor.borderControl),
                            lineWidth: current ? CouliFocus.width : CouliComponentMetric.controlBorderWidth
                        )
                    }
                    .frame(width: layout.cellWidth, height: layout.cellHeight)
            }
        }
    }
}

private struct CodeRowWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

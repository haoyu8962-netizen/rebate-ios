import SwiftUI

/// 6 个验证码格子的尺寸（共性 7）：格宽按可用宽度均分（320pt 宽也在一行内），格高随字号增高；数字字号随字号放大，
/// 但不超过格子容纳得下的大小。纯函数，单测覆盖 320pt × 100% / 200%。
public struct CouliCodeLayout: Equatable, Sendable {
    public let cellWidth: CGFloat
    public let cellHeight: CGFloat
    public let fontSize: CGFloat
    public let spacing: CGFloat

    /// 设计稿：格宽 52、高 56、间距 12、数字 32（390 宽）。
    public static let designWidth: CGFloat = 52
    public static let designHeight: CGFloat = 56
    public static let designFont: CGFloat = 32
    public static let designSpacing: CGFloat = 12
    /// 数字到格边的最小留白（每侧）。
    static let inset: CGFloat = 4

    /// - availableWidth：格子行的可用宽度；0 或未测得时按设计稿。
    /// - scale：系统字号相对默认的倍数（1 = 默认，2 = 200%）。
    public static func compute(availableWidth: CGFloat, count: Int = 6,
                               scale: CGFloat) -> CouliCodeLayout {
        let gaps = CGFloat(max(count - 1, 0))
        let width = availableWidth > 0
            ? availableWidth : designWidth * CGFloat(count) + designSpacing * gaps
        let spacing = min(designSpacing, max(4, (width - designWidth * CGFloat(count)) / max(gaps, 1)))
        let cell = max(1, (width - spacing * gaps) / CGFloat(count))
        let wanted = designFont * max(scale, 1)
        // 数字宽约 0.62 字号（等宽数字）；格子放不下时封顶。
        let fits = (cell - inset * 2) / 0.62
        let font = max(12, min(wanted, fits))
        let height = max(designHeight, font * 1.3 + inset * 2)
        return CouliCodeLayout(cellWidth: cell, cellHeight: height, fontSize: font, spacing: spacing)
    }
}

/// 六格只负责排版，系统填充、粘贴和读屏共用一个原生输入框。
public struct CouliCodeCells: View {
    private let code: Binding<String>
    private let hasError: Bool
    private let label: String
    private let identifier: String
    private let doneTitle: String
    private let focused: Binding<Bool>
    private let hint: String

    public init(code: Binding<String>, hasError: Bool, label: String, identifier: String,
                doneTitle: String, focused: Binding<Bool>, hint: String = "") {
        self.code = code
        self.hasError = hasError
        self.label = label
        self.identifier = identifier
        self.doneTitle = doneTitle
        self.focused = focused
        self.hint = hint
    }

    @State private var width: CGFloat = 0
    @ScaledMetric(relativeTo: .title) private var scaled: CGFloat = 100

    private var layout: CouliCodeLayout {
        CouliCodeLayout.compute(availableWidth: width, scale: scaled / 100)
    }

    public var body: some View {
        let layout = layout
        let digits = Array(code.wrappedValue)
        ZStack {
            HStack(spacing: layout.spacing) {
                ForEach(0..<6, id: \.self) { index in
                    let current = index == digits.count && focused.wrappedValue
                    Text(verbatim: index < digits.count ? String(digits[index]) : "")
                        .font(.system(size: layout.fontSize, weight: .bold).monospacedDigit())
                        .foregroundColor(CouliColor.textPrimary)
                        .lineLimit(1)
                        .frame(
                            minWidth: 0,
                            maxWidth: layout.cellWidth,
                            minHeight: layout.cellHeight,
                            maxHeight: layout.cellHeight
                        )
                        .background(
                            RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                                .fill(CouliColor.backgroundSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous)
                                .strokeBorder(
                                    current ? CouliColor.focusRing
                                        : (hasError ? CouliColor.statusErrorText : CouliColor.borderControl),
                                    lineWidth: current ? 2 : 1
                                )
                        )
                }
            }
            .accessibilityHidden(true)
            CodeTextInput(code: code, focused: focused, label: label, identifier: identifier,
                          doneTitle: doneTitle, hint: hint)
                .frame(maxWidth: .infinity, minHeight: layout.cellHeight, maxHeight: layout.cellHeight)
        }
        .frame(maxWidth: .infinity)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: CodeRowWidthKey.self, value: proxy.size.width)
            }
        )
        .onPreferenceChange(CodeRowWidthKey.self) { width = $0 }
    }
}

private struct CodeRowWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

import DesignSystem
import SwiftUI

// 系统控件直接用、尺寸取令牌、0 / 1 / 2 与命中区扩展：都不拦（LINT-STYLE-ios）。
// 注释里写到 .padding(13)、"#FF5500"、UITabBarAppearance 也不拦。
private enum FixtureMetric {
    static let hitBleed: CGFloat = 13
    static let hairline: CGFloat = 1
    static let none: CGFloat = 0
}

private struct FixtureLayout {
    let spacing: CGFloat
    let counts = ["a": 13]
    var rowSpacing: CGFloat?
    let limits = ["b": 14]
    let cornerRadius: CGFloat?
    let weights = ["c": 15]
}

private struct FixtureNeighbors {
    let cornerRadius = CouliRadius.card
    let columns = UIDevice.current.userInterfaceIdiom == .pad ? 4 : 3
    let row = HStack(spacing: CouliSpacing.s2) { Color.clear }
    let limit = columns > 3 ? 40 : 30
    let count = shape.cornerRadius == CouliRadius.card ? 4 : 3
    let indexed = Color.clear.frame(width: widths[wide ? 3 : 0]).padding(widths[wide ? 3 : 0]).cornerRadius(widths[3])
    let stack = HStack(spacing: widths[wide ? 3 : 0]) { Color.clear }
    let hint = Color.clear.opacity(pressedKeys.isEmpty ? 0 : 1)
    let lifted = Color.clear.shadow(color: count > 3 ? tint : .clear, radius: active ? radii[3] : 0)
}

struct SystemControls: View {
    @State private var isOn = false
    @State private var text = ""
    @State private var choice = 0
    @State private var zoomed = false
    @State private var isCompressed = false

    var body: some View {
        Form {
            Toggle(text, isOn: $isOn)
            TextField(text, text: $text)
            Picker(text, selection: $choice) { Text(verbatim: text) }
            Button(text) { isOn = true }.buttonStyle(CouliPlainButtonStyle())
        }
        .sheet(isPresented: $isOn) { Color.clear }
        .toolbar(.hidden, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(isOn)
        .onTapGesture(count: 2) { zoomed.toggle() }
        .padding(CouliSpacing.s3)
        .padding(.top, 2)
        .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
        .frame(height: 1)
        .background(RoundedRectangle(cornerRadius: CouliRadius.card).fill(CouliColor.backgroundSurface))
        .couliShadow(.card)
        .opacity(zoomed ? 1 : 0)
        .opacity(isCompressed ? 1 : 0)
        .padding(EdgeInsets(top: CouliSpacing.s2, leading: 0, bottom: CGFloat(1), trailing: 0))
    }
}

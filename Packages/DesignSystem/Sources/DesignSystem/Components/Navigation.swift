import SwiftUI

/// 二级页导航栏（GUIDE §3「导航栏」）：最小高 44，左侧返回（44 命中区），标题居中 body/600；右侧可放同尺寸操作。
/// 标题封顶在辅助字号第 2 档（03 §10.4，约 200%），长按用大内容查看器。
public struct NavBar<Trailing: View>: View {
    private let title: String
    private let backLabel: String?
    private let onBack: () -> Void
    private let trailing: Trailing
    private let foreground: Color

    /// - Parameters:
    ///   - backLabel: 返回按钮读屏名称（字典文案）；nil 时不显示返回（一级页）。
    ///   - foreground: 返回图标与标题的颜色；缺省主文字色（H5 容器按页面设置的标题栏配色传入）。
    public init(
        title: String,
        backLabel: String?,
        foreground: Color = CouliColor.textPrimary,
        onBack: @escaping () -> Void = {},
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.foreground = foreground
        self.title = title
        self.backLabel = backLabel
        self.onBack = onBack
        self.trailing = trailing()
    }

    public var body: some View {
        CenteredNavigationLayout {
            ZStack {
                if let backLabel {
                    Button(action: onBack) {
                        CouliIconView(.back)
                            .foregroundColor(foreground)
                            .couliHitTarget()
                    }
                    .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
                    .accessibilityLabel(Text(verbatim: backLabel))
                } else {
                    Color.clear.frame(width: CouliHitTarget.minimum, height: CouliHitTarget.minimum)
                }
            }
            Text(verbatim: title)
                .couliFont(.body, weight: .couliSemibold)
                .foregroundColor(foreground)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityShowsLargeContentViewer()
            ZStack {
                Color.clear.frame(width: CouliHitTarget.minimum, height: CouliHitTarget.minimum)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                trailing.buttonStyle(NavigationActionStyle())
            }
        }
        .padding(.horizontal, CouliSpacing.s1)
        .frame(minHeight: CouliHitTarget.minimum)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// 两端按较宽的一边等量留白。空尾槽、长标题和放大后的「关闭」都以整栏中心对齐。
private struct CenteredNavigationLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let side = edgeWidth(subviews)
        let width = proposal.width ?? subviews[1].sizeThatFits(.unspecified).width + 2 * side
        let title = subviews[1].sizeThatFits(.init(width: max(0, width - 2 * side), height: nil))
        let height = max(title.height, subviews[0].sizeThatFits(.unspecified).height,
                         subviews[2].sizeThatFits(.unspecified).height)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let side = edgeWidth(subviews)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                          proposal: .init(width: max(0, bounds.width - 2 * side), height: nil))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
    }

    private func edgeWidth(_ views: Subviews) -> CGFloat {
        max(views[0].sizeThatFits(.unspecified).width, views[2].sizeThatFits(.unspecified).width)
    }
}

private struct NavigationActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .couliHitTarget()
            .background(configuration.isPressed ? CouliColor.backgroundMuted : .clear,
                        in: RoundedRectangle(cornerRadius: CouliRadius.small))
            .modifier(CouliFocusRing(cornerRadius: CouliRadius.small, onBrand: false, inside: false))
    }
}

public extension NavBar where Trailing == EmptyView {
    init(title: String, backLabel: String?, onBack: @escaping () -> Void = {}) {
        self.init(title: title, backLabel: backLabel, onBack: onBack) { EmptyView() }
    }
}

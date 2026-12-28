import SwiftUI

/// 置顶帮助先于系统分段选择器朗读，但不推移分段、搜索与筛选。
/// 保留控件在视图树里的顺序，只给系统纵向布局调整首项位置。
struct OrderControlsLayout: Layout {
    let pinned: Bool
    private let stack = AnyLayout(VStackLayout(alignment: .leading, spacing: 0))

    static var layoutProperties: LayoutProperties {
        VStackLayout.layoutProperties
    }

    private func visualOrder(_ subviews: Subviews) -> Subviews {
        guard pinned, subviews.count > 1 else { return subviews }
        return subviews[Array(subviews.indices.dropFirst()) + [subviews.startIndex]]
    }

    func makeCache(subviews: Subviews) -> AnyLayout.Cache {
        stack.makeCache(subviews: visualOrder(subviews))
    }

    func updateCache(_ cache: inout AnyLayout.Cache, subviews: Subviews) {
        stack.updateCache(&cache, subviews: visualOrder(subviews))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout AnyLayout.Cache) -> CGSize {
        stack.sizeThatFits(proposal: proposal, subviews: visualOrder(subviews), cache: &cache)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout AnyLayout.Cache
    ) {
        stack.placeSubviews(in: bounds, proposal: proposal, subviews: visualOrder(subviews), cache: &cache)
    }
}

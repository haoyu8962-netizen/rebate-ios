#if DEBUG
import DesignSystem
import SwiftUI
import UIKit

/// 组件目录：分享页业务组件（APP-13s）——分享序号圈、素材格（加载中 / 已加载未选 / 已选带序号 / 海报角标 / 失败可重试）、
/// 文案段勾选（可改 / 固定段禁用）。商品摘要 ShareProductSummary 由 BadgedTitle、PriceTag、PriceSubLine 组成，各件已在上面。
struct CatalogShareSamples: View {
    @State private var ticked = true

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            Text(verbatim: "ShareOrderBadge · ShareMaterialTile · ShareCheckToggleStyle")
                .couliFont(.footnote, weight: .couliSemibold)
                .foregroundColor(CouliColor.textSecondary)
                .padding(.top, CouliSpacing.s2)
            HStack(spacing: CouliSpacing.s3) {
                ShareOrderBadge(number: nil)
                ShareOrderBadge(number: 1)
                ShareOrderBadge(number: 2)
                ShareOrderBadge(number: nil, enabled: false)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: CouliSpacing.s2), count: 4),
                      spacing: CouliSpacing.s2) {
                tile(.loading, number: nil)
                tile(.loaded, number: nil)
                tile(.loaded, number: 1, poster: "含二维码")
                tile(.failed, number: nil)
            }
            Toggle(isOn: $ticked) { Text(verbatim: "标题") }
                .toggleStyle(ShareCheckToggleStyle())
            Toggle(isOn: .constant(true)) { Text(verbatim: "下单口令（必选）") }
                .toggleStyle(ShareCheckToggleStyle())
                .disabled(true)
        }
    }

    private func tile(_ state: ShareMaterialImageState, number: Int?, poster: String? = nil) -> some View {
        ShareMaterialTile(
            image: state == .loaded ? Self.sample : nil, state: state, number: number, posterLabel: poster,
            accessibilityLabel: "商品图", selectLabel: "选择这张图", selectedValue: number.map { "已选，第 \($0) 张" },
            retryLabel: "重试", onOpen: {}, onToggle: {}, onRetry: {}
        )
    }

    /// 样例图：品牌浅底上一个品牌色圆（只在目录里用）。
    private static let sample: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 120))
        .image { context in
            UIColor(CouliColor.brandSubtle).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
            UIColor(CouliColor.brandPrimary).setFill()
            UIBezierPath(ovalIn: CGRect(x: 30, y: 30, width: 60, height: 60)).fill()
        }
}
#endif

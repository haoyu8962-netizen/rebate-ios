import DesignSystem
import HomeCore
import SwiftUI

/// 活动卡使用运营下发的图片和文字。素材含字时完整显示，保留文字入口和原始推广标识。
struct HomeActivityCell: View {
    let item: HomeItemUi
    let controller: HomeController
    @Environment(\.dynamicTypeSize) private var size

    static func canShow(_ item: HomeItemUi) -> Bool {
        guard !item.imageFailed else { return false }
        if item.title != nil {
            return item.tap != nil
        }
        return item.imageTicket != nil && ProductImageSource.url(item.image) != nil
    }

    private var spokenLabel: String {
        // 图片说明有时是商品名，不能覆盖用户看到的活动标题。相同内容只念一次。
        var parts: [String] = []
        for value in [item.adLabel, item.title, item.subtitle, item.spokenName, item.badge].compactMap(\.self) {
            let part = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty, !parts.contains(part) {
                parts.append(part)
            }
        }
        return parts.joined(separator: PriceTerms.spokenPause)
    }

    var body: some View {
        // 保持同一个图片视图，加载完成时只启用按钮，避免重新创建加载器。
        Button {
            if let tap = item.tap {
                controller.open(tap)
            }
        } label: {
            content.contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.card))
        .disabled(item.tap == nil)
        .accessibilityHidden(item.tap == nil)
        .accessibilityLabel(Text(verbatim: spokenLabel))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            HomeAdBadge(label: item.adLabel, spoken: false)
            if ProductImageSource.url(item.image) != nil {
                HomeItemImage(item: item, controller: controller, contentMode: .fit)
                    .aspectRatio(2, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous))
            }
            if let title = item.title {
                Text(verbatim: title).couliFont(.footnote, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textPrimary)
                    .lineLimit(size.isAccessibilitySize ? nil : 2).fixedSize(horizontal: false, vertical: true)
                    .couliLineBox(.footnote)
            }
            if let subtitle = item.subtitle {
                Text(verbatim: subtitle).couliFont(.caption).foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .couliLineBox(.caption)
            }
            if let badge = item.badge {
                Text(verbatim: badge).couliFont(.caption).foregroundColor(CouliColor.textLink)
            }
        }
        .frame(maxWidth: .infinity, minHeight: CouliComponentMetric.gridCellMinHeight - CouliSpacing.s3 * 2,
               alignment: .leading)
        .padding(CouliSpacing.s3)
        .homeCard()
        .accessibilityElement(children: .ignore)
    }
}

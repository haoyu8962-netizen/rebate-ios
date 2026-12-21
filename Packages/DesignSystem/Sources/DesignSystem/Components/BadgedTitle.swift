import SwiftUI
import UIKit

/// 标题前放平台来源标签（行内，和标题同一段文字一起换行）。读屏合为一项、来源在前（adaptation-a11y-spec §8）。
/// `isHeader`：详情页的「平台 + 商品名」是页面标题（A11yFocusProduct 第 10 项「平台、商品名，标题」，03 §10.5），
/// 读屏角色为标题，可用标题转子定位；列表卡里的不是。
public struct BadgedTitle: View {
    private let platform: String
    private let platformCode: String?
    private let title: String
    private let style: CouliTextStyle
    private let weight: Font.Weight
    private let lineLimit: Int?
    private let solidBadge: Bool
    private let isHeader: Bool
    private let color: Color
    @ScaledMetric private var fontSize: CGFloat
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    public init(
        platform: String,
        platformCode: String? = nil,
        title: String,
        style: CouliTextStyle,
        weight: Font.Weight = .regular,
        lineLimit: Int?,
        solidBadge: Bool = false,
        isHeader: Bool = false,
        color: Color = CouliColor.textPrimary
    ) {
        self.color = color
        self.platform = platform
        self.platformCode = platformCode
        self.title = title
        self.style = style
        self.weight = weight
        self.lineLimit = lineLimit
        self.solidBadge = solidBadge
        self.isHeader = isHeader
        _fontSize = ScaledMetric(wrappedValue: style.baseSize, relativeTo: style.relativeTo)
    }

    public var body: some View {
        let badge = renderBadge()
        // 标签在这一行的行框内上下居中（设计稿 vertical-align: top，高 20 落在 21 的行高里）。
        let font = CouliFontMetrics.font(fontSize)
        let offset = (font.ascender + font.descender - badge.size.height) / 2
        (Text(Image(uiImage: badge)).baselineOffset(offset) + Text(verbatim: " " + title))
            .couliFont(style, weight: weight)
            .foregroundColor(color)
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: Self.accessibilityText(platform: platform, title: title)))
            .accessibilityAddTraits(Self.accessibilityTraits(isHeader: isHeader))
    }

    /// 合并朗读的文字：来源在前（「淘宝，标题」）。
    nonisolated static func accessibilityText(platform: String, title: String) -> String {
        platform + PriceTerms.spokenPause + title
    }

    /// 读屏角色：详情标题为标题（isHeader），其余为静态文字。
    static func accessibilityTraits(isHeader: Bool) -> AccessibilityTraits {
        isHeader ? [.isStaticText, .isHeader] : .isStaticText
    }

    @ViewBuilder private var titleBadge: some View {
        if solidBadge, let platformCode, ["taobao", "tmall", "jd", "pdd"].contains(platformCode) {
            Text(verbatim: platform)
                .couliFont(.caption, weight: .couliMedium)
                .foregroundColor(CouliColor.token("button.primary.default.text"))
                .padding(.horizontal, CouliSpacing.s1)
                .frame(minHeight: CouliComponentMetric.badgeMinHeight)
                .background(
                    CouliColor.token("platform.tag." + platformCode),
                    in: RoundedRectangle(cornerRadius: CouliRadius.tag)
                )
                .fixedSize()
        } else {
            PlatformBadge(platform, platformCode: platformCode)
        }
    }

    @MainActor
    private func renderBadge() -> UIImage {
        let renderer = ImageRenderer(
            content: titleBadge
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .environment(\.colorScheme, colorScheme)
        )
        renderer.scale = displayScale
        return renderer.uiImage ?? UIImage()
    }
}

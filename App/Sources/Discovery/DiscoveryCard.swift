import DesignSystem
import SwiftUI

struct DiscoveryCard: View {
    let row: DiscoveryFeed.Row
    let status: String?
    let canSearch: Bool
    let open: () -> Void
    private let texts = AppSearchTexts()

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            // 热销榜名次角标（ui-rules README §2「各页面只许加自己的角标」）。销量行落位待定（README §5 N-2），交付稿热销榜卡也没画销量，
            // 定稿前不显示销量（row.sales 照旧解析保留）。
            if let rank = row.rank {
                Text(verbatim: "#\(rank)").couliFont(.body, weight: .couliBold)
                    .foregroundColor(CouliColor.brandEmphasis)
            }
            if row.invalid {
                unavailable
            } else {
                let base = ProductCardMapper.map(row.card, texts: texts.text)
                let data = ProductCardMapper.applyPurchaseStatus(base.data, statusRaw: status, texts: texts.text)
                let read = SearchCardPresentation(data, item: row.card, grid: false, texts: texts.text, readOnly: true)
                // 整卡点击用 Button + 按压态（ios.md §5，不用 .onTapGesture）；读屏仍由卡内整卡一项承担，children 保持 contain。
                Button(action: open) {
                    ProductCard(data, onBuy: {}, onOpen: open, spokenLabel: read.summary, search: read, image: {
                        ProductRemoteImage(url: ProductImageSource.url(row.card["image"]))
                    })
                    .contentShape(Rectangle())
                }
                .buttonStyle(CardPressButtonStyle())
                .accessibilityElement(children: .contain)
            }
        }
    }

    private var unavailable: some View {
        HStack(alignment: .top, spacing: CouliSpacing.s3) {
            ProductRemoteImage(url: ProductImageSource.url(row.card["image"]))
                .frame(width: 80, height: 80)
                .clipShape(RoundedRectangle(cornerRadius: CouliRadius.card))
                .saturation(0)
            VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                if !row.title.isEmpty {
                    Text(verbatim: row.title).couliFont(.body).lineLimit(3)
                }
                Text(verbatim: texts.text("favorite.invalid")).couliFont(.footnote)
                if canSearch, row.keyword != nil {
                    CouliButton(DiscoveryTexts.similar, kind: .secondary, size: .compact, action: open)
                }
            }
        }
        .padding(CouliSpacing.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundColor(CouliColor.textSecondary)
    }
}

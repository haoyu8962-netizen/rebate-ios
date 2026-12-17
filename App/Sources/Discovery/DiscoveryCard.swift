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
            if let rank = row.rank {
                CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                    Text(verbatim: "#\(rank)").couliFont(.body, weight: .couliBold)
                        .foregroundColor(CouliColor.brandEmphasis)
                    if let sales = row.sales, !sales.isEmpty {
                        Text(verbatim: texts.format(
                            row.platform == "taobao" ? "rank.sales.tb" : "rank.sales.neutral",
                            ["sales": sales]
                        ))
                        .couliFont(.footnote).foregroundColor(CouliColor.textSecondary)
                    }
                }
            }
            if row.invalid {
                unavailable
            } else {
                let base = ProductCardMapper.map(row.card, texts: texts.text)
                let data = ProductCardMapper.applyPurchaseStatus(base.data, statusRaw: status, texts: texts.text)
                let read = SearchCardPresentation(data, item: row.card, grid: false, texts: texts.text, readOnly: true)
                ProductCard(data, onBuy: {}, onOpen: open, spokenLabel: read.summary, search: read, image: {
                    ProductRemoteImage(url: ProductImageSource.url(row.card["image"]))
                })
                .contentShape(Rectangle()).onTapGesture(perform: open)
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

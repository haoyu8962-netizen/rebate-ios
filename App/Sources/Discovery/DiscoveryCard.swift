import DesignSystem
import SwiftUI

struct DiscoveryCard: View {
    let row: DiscoveryFeed.Row
    let status: String?
    let framed: Bool
    let open: () -> Void
    let buy: (() -> Void)?
    private let texts = AppSearchTexts()

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            if let rank = row.rank {
                HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s2) {
                    Text(verbatim: "#\(rank)").couliFont(.body, weight: .couliBold)
                        .foregroundColor(CouliColor.brandEmphasis)
                    if let sales = row.sales, !sales.isEmpty {
                        Text(verbatim: texts.format(row.platform == "taobao" ? "rank.sales.tb" : "rank.sales.neutral",
                                                    ["sales": sales]))
                            .couliFont(.footnote)
                            .foregroundColor(CouliColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            let base = ProductCardMapper.map(row.card, texts: texts.text)
            let data = ProductCardMapper.applyPurchaseStatus(base.data, statusRaw: status, texts: texts.text)
            let read = SearchCardPresentation(
                data,
                item: row.card,
                grid: false,
                texts: texts.text,
                readOnly: buy == nil
            )
            let ad = (row.card["ad_label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let spoken = ad.map { $0 + PriceTerms.spokenPause + read.summary } ?? read.summary
            ProductCard(data, onBuy: { buy?() }, onOpen: open, spokenLabel: spoken,
                        opensContent: true, framed: framed, search: read, image: {
                            ProductRemoteImage(url: ProductImageSource.url(row.card["image"]))
                                .overlay(alignment: .topLeading) {
                                    if let ad {
                                        CouliTag(ad, style: .outline)
                                            .padding(CouliSpacing.s1)
                                            .accessibilityHidden(true)
                                    }
                                }
                        })
                        .accessibilityElement(children: .contain)
        }
    }
}

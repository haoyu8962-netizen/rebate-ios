import DesignSystem
import ProductSearch
import SwiftUI

/// BR-PRICE-08、14。初查没有商品卡，复核时才买不了则保留标题和问 AI，不再展示旧报价。
struct ProductStoppedDetail: View {
    let stop: ProductStop
    let config: ProductPageConfig

    private var message: String {
        config.texts.text(stop.reason.messageKey)
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: CouliSpacing.s4) {
                        if stop.duringPurchase, let title = stop.title {
                            Text(verbatim: title)
                                .couliFont(.body)
                                .foregroundColor(CouliColor.textSecondary)
                                .accessibilityIdentifier("product.stopped.title")
                                .couliProbe("product.stopped.title", role: "title")
                        }
                        Text(verbatim: message)
                            .couliFont(.body, weight: .couliSemibold)
                            .foregroundColor(CouliColor.textPrimary)
                            .accessibilityIdentifier("product.stopped.reason")
                            .couliProbe("product.stopped.reason", role: "status")
                        if !stop.duringPurchase {
                            search
                        }
                    }
                    .multilineTextAlignment(.center)
                    .padding(CouliSpacing.s6)
                    .frame(maxWidth: ProductLayout.maxContentWidth)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
            if stop.duringPurchase {
                ProductBottomBarShell {
                    ProductBottomBarLayout {
                        if config.showAgent {
                            ProductBarEntry(icon: .chat, title: config.texts.text(ProductKeys.askAI),
                                            probeID: "product.askAI", action: config.onAskAI)
                                .accessibilityIdentifier("product.askAI")
                        }
                        search
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("product.stopped")
    }

    private var search: some View {
        CouliButton(config.texts.text(stop.searchKey), fillsWidth: stop.duringPurchase) {
            config.onSimilar(stop.searchProduct)
        }
        .accessibilityIdentifier("product.stopped.similar")
        .couliProbe("product.stopped.similar", role: "hit")
    }
}

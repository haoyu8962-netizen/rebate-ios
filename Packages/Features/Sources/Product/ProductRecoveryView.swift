import DesignSystem
import ProductSearch
import SwiftUI

/// 进页即不可售时只保留原因与搜索动作。购买复核才下架时保留商品名称和问 AI。
struct ProductRecoveryView<Accessory: View>: View {
    let notice: ProductEntryNotice
    let text: (name: String?, action: String)
    let message: String
    let onSearch: () -> Void
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: CouliSpacing.s4) {
                        if notice.afterPurchase, let name = text.name {
                            Text(verbatim: name)
                                .couliFont(.body)
                                .foregroundColor(CouliColor.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(verbatim: message)
                            .couliFont(.body, weight: .couliSemibold)
                            .foregroundColor(CouliColor.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        if !notice.afterPurchase {
                            searchButton
                        }
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: ProductLayout.maxContentWidth)
                    .padding(CouliSpacing.s5)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
            if notice.afterPurchase {
                ProductBottomBarShell {
                    ProductBottomBarLayout {
                        accessory()
                        searchButton
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(notice.reason == .offShelf ? "product.offShelf" : "product.noRebate")
    }

    private var searchButton: some View {
        CouliButton(text.action, fillsWidth: notice.afterPurchase, action: onSearch)
            .accessibilityIdentifier(text.name == nil ? "product.searchByName" : "product.similar")
            .couliProbe("product.recovery.search", role: "hit")
    }
}

import DesignSystem
import SwiftUI

/// 搜索布局的短期锚点。原序号用于区分同一商品在结果中出现多次的情形，不保存到历史。
@MainActor struct SearchResultAnchor {
    let round: Int
    let index: Int
    let platform: String
    let product: String

    init?(snapshot: SearchSnapshot, index: Int) {
        let base = index >= SearchView.fallbackIndexBase ? SearchView.fallbackIndexBase : 0
        let items = base == 0 ? snapshot.items : snapshot.fallbackItems
        guard items.indices.contains(index - base) else { return nil }
        let item = items[index - base]
        guard let key = item["product_key"] as? String, !key.isEmpty else { return nil }
        platform = item["platform"] as? String ?? ""
        product = key
        round = snapshot.queryRound
        self.index = index
    }

    func resolve(_ snapshot: SearchSnapshot) -> Int? {
        guard round == snapshot.queryRound else { return nil }
        let base = index >= SearchView.fallbackIndexBase ? SearchView.fallbackIndexBase : 0
        let items = base == 0 ? snapshot.items : snapshot.fallbackItems
        func matches(_ item: [String: Any]) -> Bool {
            item["product_key"] as? String == product && (item["platform"] as? String ?? "") == platform
        }
        if items.indices.contains(index - base), matches(items[index - base]) {
            return index
        }
        return items.firstIndex(where: matches).map { $0 + base }
    }
}

extension SearchView {
    var supportsGrid: Bool {
        let width = min(resultsWidth, SearchLayout.maxContentWidth) - CouliSpacing.s4 * 2 - CouliSpacing.s3
        return width >= minimumColumnWidth * 2
    }

    var showsGrid: Bool {
        page.prefersGrid && supportsGrid
    }

    var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: CouliSpacing.s3, alignment: .topLeading),
              count: showsGrid ? 2 : 1)
    }

    var layoutToggle: some View {
        Button {
            let top = SearchViewportTop.topCard(scrollTracker.frames)?.index ?? visible.min()
            if let top {
                // 从双列切回单列，优先恢复之前翻到的右侧商品。
                let prior = page.layoutAnchor?.resolve(snapshot)
                let index = prior.flatMap { showsGrid && $0 / 2 == top / 2 ? $0 : nil } ?? top
                page.layoutAnchor = SearchResultAnchor(snapshot: snapshot, index: index)
            }
            page.prefersGrid.toggle()
        } label: {
            Image(systemName: showsGrid ? "rectangle.grid.1x2" : "square.grid.2x2")
                .couliFont(.body)
                .foregroundColor(CouliColor.textPrimary)
                .couliHitTarget()
        }
        .buttonStyle(CouliPlainButtonStyle())
        .accessibilityLabel(Text(verbatim: texts.text(showsGrid ? SearchKeys.toList : SearchKeys.toGrid)))
        .accessibilityIdentifier("search.layout.toggle")
        .couliFlowPushTrailing()
    }

    func restoreDetailAnchor(_ proxy: ScrollViewProxy) {
        defer { page.detailAnchor = nil }
        guard let index = page.detailAnchor?.resolve(snapshot), page.restoreTarget == nil else { return }
        // 仍在视口里时保留原偏移；重建才按商品找回。
        if let frame = scrollTracker.frames[index], frame.maxY > 0, frame.minY < resultsHeight {
            return
        }
        proxy.scrollTo(index, anchor: .center)
    }

    @ViewBuilder var resultCards: some View {
        if !snapshot.items.isEmpty {
            LazyVGrid(columns: columns, spacing: CouliSpacing.s3) {
                ForEach(Array(snapshot.items.enumerated()), id: \.offset) { index, item in
                    card(item, index: index, prefix: "search.card")
                        .id(index)
                        .onAppear {
                            if index == snapshot.items.count - 1 {
                                controller.loadMore()
                            }
                        }
                }
            }
        }
    }

    func cardMapping(_ item: [String: Any], platform: String, offShelf: Bool) -> ProductCardMapping {
        var mapping = ProductCardMapper.map(item, texts: texts.text, buyEnabled: !offShelf)
        // 平台购买状态（features.platform_status，R2-01）：维护中置灰「稍后再试」，未开放置灰「{平台}返利即将开放」，
        // 未开放还隐藏返利金额与预估返后（R3-02，设计稿 ProductCardDegrade ①）。
        mapping.data = ProductCardMapper.applyPurchaseStatus(
            mapping.data, statusRaw: page.purchaseStatusRaw(platform: platform), texts: texts.text
        )
        // 本页购买状态（APP-06b）：这张卡的 open 在途显示加载态；42901 限流期间置灰（共性第 11 条）
        if mapping.data.buyState == .normal, let purchase = page.purchaseController?.state {
            if purchase.phase == .loading, purchase.owns(item) {
                mapping.data.buyState = .loading
            } else if purchase.rateLimited {
                mapping.data.buyState = .disabled
            }
        }
        return mapping
    }
}

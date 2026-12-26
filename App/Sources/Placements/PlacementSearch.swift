import DesignSystem
import HomeCore
import SwiftUI

/// 与自然结果的控制器、商品索引和翻页状态完全分开。
struct PlacementProducts: View {
    let content: PlacementContent
    @Environment(\.dynamicTypeSize) private var size

    private struct Row: Identifiable {
        let item: PlacementItem
        let data: ProductCardData
        var id: Int {
            item.id
        }

        var spoken: String {
            let base = HomeProductCardMetrics.accessibilityLabel(data)
            guard let label = item.adLabel, !base.components(separatedBy: PriceTerms.spokenPause).contains(label)
            else { return base }
            return label + PriceTerms.spokenPause + base
        }
    }

    private var rows: [Row] {
        content.items.compactMap { item in
            guard let product = item.product else { return nil }
            let mapped = ProductCardMapper.map(product.fields.mapValues(\.anyValue), texts: AppSearchTexts().text,
                                               buyEnabled: false)
            return Row(item: item, data: mapped.data)
        }
    }

    var body: some View {
        let cards = rows
        let width = cards.reduce(CGFloat(144)) { width, row in
            max(width, HomeProductCardMetrics.requiredWidth(row.data, style: .scroll, dynamicTypeSize: size))
        }
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            if content.page.title != nil || content.page.more != nil {
                header
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: CouliSpacing.s3) {
                    ForEach(cards) { row in
                        HomeProductCard(
                            row.data, style: .scroll, index: row.id, width: width, spokenLabel: row.spoken,
                            onOpen: { content.open(row.item) }, image: {
                                // 图像按填充模式裁剪，推广标识单独对齐到最终可见的图片框。
                                CouliColor.backgroundPlaceholder
                                    .overlay { ProductRemoteImage(url: ProductImageSource.url(row.item.image)) }
                                    .clipped()
                                    .overlay(alignment: .topLeading) { PlacementAd(label: row.item.adLabel) }
                                    .accessibilityHidden(true)
                            }
                        )
                        .background(content.visibility(row.item))
                    }
                }
                // 预售与长金额需要额外行，让横滑区按整排的实际内容取高。
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("search.placement.products")
    }

    private var header: some View {
        HStack {
            if let title = content.page.title {
                Text(verbatim: title).couliFont(.body, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textPrimary).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: CouliSpacing.s2)
            if content.page.more != nil {
                Button { content.open(nil) } label: {
                    HStack(spacing: CouliSpacing.s1) {
                        Text(verbatim: content.home.controller.text("home.more")).couliFont(.footnote)
                        CouliIconView(.chevron, size: CouliComponentMetric.iconSmall)
                    }
                    .foregroundColor(CouliColor.textSecondary)
                    .frame(
                        minWidth: CouliComponentMetric.controlMinHeight,
                        minHeight: CouliComponentMetric.controlMinHeight
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(CouliPlainButtonStyle())
                .accessibilityIdentifier("search.placement.more")
            }
        }
    }
}

struct PlacementBanner: View {
    let content: PlacementContent
    @State private var images: [Int: UIImage] = [:]
    @State private var selected = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var slides: [PlacementItem] {
        content.items.filter { images[$0.id] != nil }
    }

    var body: some View {
        let list = slides
        let ids = list.map(\.id)
        let active = ids.contains(selected) ? selected : (ids.first ?? 0)
        VStack(spacing: 0) {
            if !list.isEmpty {
                TabView(selection: Binding(get: { active }, set: { selected = $0 })) {
                    ForEach(list) { item in
                        slide(item).tag(item.id)
                            .background {
                                if active == item.id {
                                    content.visibility(item)
                                }
                            }
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: list.count > 1 ? .always : .never))
                .aspectRatio(1 / content.page.ratio, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: CouliRadius.button, style: .continuous))
                .accessibilityIdentifier("search.placement.banner")
                .task(id: Cycle(ids: ids, active: active, enabled: !reduceMotion && !voiceOver)) {
                    guard !reduceMotion, !voiceOver, ids.count > 1, content.page.autoplayMillis > 0,
                          let index = ids.firstIndex(of: active) else { return }
                    try? await Task.sleep(for: .milliseconds(max(1000, content.page.autoplayMillis)))
                    guard !Task.isCancelled else { return }
                    withAnimation { selected = ids[(index + 1) % ids.count] }
                }
            } else {
                Color.clear.frame(height: 0).accessibilityHidden(true)
            }
        }
        .task(id: content.items.map(\.image)) { await load() }
    }

    private struct Cycle: Equatable {
        let ids: [Int]
        let active: Int
        let enabled: Bool
    }

    private func load() async {
        let valid = Set(content.items.map(\.id))
        images = images.filter { valid.contains($0.key) }
        for item in content.items {
            guard !Task.isCancelled else { return }
            guard images[item.id] == nil, let url = item.image else { continue }
            if let image = await PlacementImage.fetch(url), !Task.isCancelled {
                images[item.id] = image
            }
        }
    }

    @ViewBuilder
    private func slide(_ item: PlacementItem) -> some View {
        if let image = images[item.id] {
            let name = item.title ?? content.home.controller.text("placement.activity")
            let spoken = [item.adLabel, name].compactMap(\.self).joined(separator: PriceTerms.spokenPause)
            let picture = GeometryReader { proxy in
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                    .overlay(alignment: .topLeading) { PlacementAd(label: item.adLabel) }
            }
            if item.target == nil {
                picture.accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: spoken))
                    .accessibilityAddTraits(.isImage)
            } else {
                Button { content.open(item) } label: { picture.contentShape(Rectangle()) }
                    .buttonStyle(CouliPlainButtonStyle())
                    .accessibilityLabel(Text(verbatim: spoken))
                    .accessibilityIdentifier("search.placement.banner.\(item.id)")
            }
        }
    }
}

private struct PlacementAd: View {
    let label: String?

    var body: some View {
        if let label {
            CouliTag(label).padding(CouliSpacing.s2).accessibilityHidden(true)
        }
    }
}

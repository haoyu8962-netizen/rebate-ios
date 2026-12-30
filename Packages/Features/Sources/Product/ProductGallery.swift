import DesignSystem
import ProductSearch
import SwiftUI

/// 商品详情的媒体区。按商品和图片组隔离页码与图片缓存，报价更新时保留当前位置。
struct ProductGallery: View {
    private let source: ProductGallerySource
    @State private var displayed: ProductGallerySource
    @State private var replacement = 0
    private let accessibilityLabel: String
    private let adLabel: String?
    private let texts: SearchTexts
    private let onPresent: (Bool) -> Void

    init(
        product: [String: Any], accessibilityLabel: String, adLabel: String?, texts: SearchTexts,
        onPresent: @escaping (Bool) -> Void
    ) {
        source = ProductGallerySource(product)
        _displayed = State(initialValue: source)
        self.accessibilityLabel = accessibilityLabel
        self.adLabel = adLabel
        self.texts = texts
        self.onPresent = onPresent
    }

    var body: some View {
        content.onChange(of: source) { next in
            if !next.extends(displayed) {
                replacement += 1
                onPresent(false)
            }
            displayed = next
        }
    }

    @ViewBuilder private var content: some View {
        if displayed.urls.isEmpty {
            ProductDetailHero(url: nil, accessibilityLabel: accessibilityLabel, adLabel: adLabel)
        } else {
            GalleryStrip(
                urls: displayed.urls, imageLabel: accessibilityLabel, adLabel: adLabel, texts: texts,
                onPresent: onPresent
            )
            .id(replacement)
        }
    }
}

/// getProduct.images 是 ShareImage 数组（{url}），首项通常与兼容字段 image 相同。
/// 搜索和粘贴进页的卡可能只有 image。只使用图片原址，不拼接、不读取其它字段。
struct ProductGallerySource: Hashable {
    private let key: String?
    private let platform: String?
    let urls: [URL]

    /// 补取只在末尾增加图片时，已有页码、已加载的图片和正在浏览的大图仍有效。
    func extends(_ previous: Self) -> Bool {
        key?.isEmpty == false && key == previous.key && platform == previous.platform
            && !previous.urls.isEmpty && urls.starts(with: previous.urls)
    }

    init(_ product: [String: Any]) {
        key = product["product_key"] as? String
        platform = product["platform"] as? String
        var ordered: [URL] = []
        func append(_ item: Any?) {
            guard let url = ProductImageSource.url(item), !ordered.contains(url) else { return }
            ordered.append(url)
        }
        append(product["image"])
        for row in product["images"] as? [Any] ?? [] {
            if ordered.count >= 9 {
                break
            }
            append((row as? [String: Any])?["url"])
        }
        urls = ordered
    }
}

private struct GalleryStrip: View {
    let urls: [URL]
    let imageLabel: String
    let adLabel: String?
    let texts: SearchTexts
    let onPresent: (Bool) -> Void

    @StateObject private var frames = ProductGalleryFrames()
    @State private var index = 0
    @State private var viewing = false
    @AccessibilityFocusState private var focus: Int?

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous)
    }

    var body: some View {
        CouliColor.backgroundPlaceholder
            .aspectRatio(ProductDetailHero.aspectRatio, contentMode: .fit)
            .overlay {
                ProductGalleryPages(count: urls.count, selection: $index) { page in
                    image(page)
                        .overlay {
                            if page == index, !viewing {
                                ProductGalleryLoad(index: page, url: urls[page], frames: frames)
                            }
                        }
                        .accessibilityHidden(page != index)
                }
            }
            .overlay { controls }
            .clipShape(shape)
            .overlay(shape.strokeBorder(CouliColor.borderSubtle, lineWidth: CouliComponentMetric.controlBorderWidth)
                .allowsHitTesting(false))
            .couliProbe("product.hero", role: "hero")
            .fullScreenCover(isPresented: $viewing, onDismiss: restoreFocus, content: {
                ProductGalleryViewer(urls: urls, frames: frames, index: $index, imageLabel: imageLabel, texts: texts)
            })
    }

    /// 角标、失败重试和页码在同一列内分配空间。大字号时重试会拿到角标与页码之间的实际余量。
    @ViewBuilder private var controls: some View {
        if adLabel != nil || urls.count > 1 || frames.phase(index) == .failed {
            VStack(spacing: CouliSpacing.s1) {
                if let adLabel {
                    CouliTag(adLabel, style: .outline)
                        .fixedSize(horizontal: false, vertical: true)
                        .couliProbe("product.adLabel", role: "ad-label", text: adLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
                Spacer(minLength: 0)
                if frames.phase(index) == .failed {
                    let failedPage = index
                    ProductGalleryRetry(texts: texts, fullScreen: false) {
                        if failedPage == index {
                            frames.retry(failedPage)
                        }
                    }
                    .id(failedPage)
                }
                Spacer(minLength: 0)
                if urls.count > 1 {
                    ProductGalleryPosition(index: $index, total: urls.count, texts: texts, fullScreen: false)
                        .fixedSize()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(CouliSpacing.s2)
        }
    }

    private func restoreFocus() {
        onPresent(false)
        focus = index
    }

    private func open(_ page: Int) {
        guard page == index, !viewing, frames.image(page) != nil else { return }
        onPresent(true)
        focus = nil
        viewing = true
    }

    private func label(_ page: Int) -> String {
        var name = (adLabel.map { $0 + PriceTerms.spokenPause } ?? "") + imageLabel
        if urls.count > 1 {
            name += PriceTerms.spokenPause + texts.format(
                "product.gallery.position.a11y", ["index": "\(page + 1)", "total": "\(urls.count)"]
            )
        }
        return name
    }

    /// 图像保留单一 Image 读屏角色，打开大图与键盘激活都走同一动作。
    @ViewBuilder private func image(_ page: Int) -> some View {
        if let photo = frames.image(page) {
            Button {
                open(page)
            } label: {
                photo.resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CouliPlainButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: label(page)))
            .accessibilityHint(Text(verbatim: texts.text("product.gallery.open")))
            .accessibilityAction { open(page) }
            .accessibilityRemoveTraits(.isButton)
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier("product.image.loaded")
            .accessibilityFocused($focus, equals: page)
        } else {
            Color.clear
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: label(page)))
                .accessibilityAddTraits(.isImage)
                .accessibilityIdentifier("product.image.\(frames.phase(page).rawValue)")
                .accessibilityFocused($focus, equals: page)
        }
    }
}

import DesignSystem
import ProductSearch
import SwiftUI
import Trade

@MainActor
public struct ProductGallerySource {
    let texts: SearchTexts
    let fetch: ShareImageStore.Fetch

    public init(texts: SearchTexts, fetch: @escaping ShareImageStore.Fetch) {
        self.texts = texts
        self.fetch = fetch
    }
}

/// 主图和大图共用一份页码。详情变更了图片列表时不把旧索引传到新图组。
struct ProductGallery: View {
    let product: [String: Any]
    let title: String
    let adLabel: String?
    let disabled: Bool
    let config: ProductPageConfig

    var body: some View {
        let urls = ProductPhotos.sources(product)
        ProductGalleryPages(urls: urls, title: title, adLabel: adLabel, disabled: disabled, config: config)
            .id(urls)
    }
}

private struct ProductGalleryPages: View {
    let urls: [URL]
    let title: String
    let adLabel: String?
    let disabled: Bool
    let config: ProductPageConfig
    @State private var current = 0
    @State private var presented = false
    @AccessibilityFocusState private var focused: Int?

    private var texts: SearchTexts {
        config.texts
    }

    var body: some View {
        Group {
            if urls.count > 1 {
                Color.clear.aspectRatio(ProductDetailHero.aspectRatio, contentMode: .fit)
                    .overlay {
                        TabView(selection: $current) {
                            ForEach(urls.indices, id: \.self) { index in
                                page(index).tag(index)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        .accessibilityIdentifier("product.gallery")
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Text(verbatim: position(current))
                            .couliFont(.footnote, weight: .couliSemibold, monospacedDigits: true)
                            .foregroundColor(CouliColor.textPrimary)
                            .padding(.vertical, CouliSpacing.s1)
                            .padding(.horizontal, CouliSpacing.s2)
                            .background(CouliColor.backgroundSurface, in: Capsule())
                            .padding(CouliSpacing.s2)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
            } else {
                page(0)
            }
        }
        .fullScreenCover(isPresented: $presented, onDismiss: { focused = current }, content: {
            if let source = config.gallery, urls.indices.contains(current) {
                RemoteImageGallery(
                    urls: urls, index: current, texts: source.texts,
                    store: ShareImageStore(fetch: source.fetch, decode: { UIImage(data: $0) }),
                    onPage: { current = $0 }, caption: caption, onDismiss: { presented = false }
                )
            }
        })
    }

    private func page(_ index: Int) -> some View {
        let name = texts.format(ProductKeys.image, ["title": title])
        let label = urls.count > 1 ? name + PriceTerms.spokenPause + position(index, spoken: true) : name
        return ProductGalleryImage(
            url: urls.indices.contains(index) ? urls[index] : nil,
            label: label, adLabel: adLabel, disabled: disabled, texts: texts,
            open: config.gallery == nil ? nil : { current = index; presented = true }
        )
        .accessibilityFocused($focused, equals: index)
        .accessibilityHidden(index != current)
    }

    private func position(_ index: Int, spoken: Bool = false) -> String {
        texts.format(spoken ? "product.gallery.position.a11y" : "product.gallery.position", [
            "index": String(index + 1), "total": String(urls.count),
        ])
    }

    private func caption(_ index: Int) -> String {
        index == 0 ? texts.text("image.name.main") : texts.format("image.name.other_n", ["n": String(index + 1)])
    }
}

private struct ProductGalleryImage: View {
    let url: URL?
    let label: String
    let adLabel: String?
    let disabled: Bool
    let texts: SearchTexts
    let open: (() -> Void)?
    @State private var phase: ProductImagePhase = .none
    @State private var attempt = 0

    private var actionTitle: String {
        phase == .failed ? texts.text("image.tap_retry") : texts.text("product.gallery.open")
    }

    var body: some View {
        let image = ProductDetailHero(url: url, accessibilityLabel: label, adLabel: adLabel, grayscale: disabled) {
            phase = $0
        }
        .id(attempt)
        if disabled || url == nil || open == nil {
            image
        } else {
            image
                .overlay(alignment: .bottomLeading) {
                    if phase == .loaded || phase == .failed {
                        hint
                            .padding(CouliSpacing.s2)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .overlay {
                    // 与图片共用一个读屏入口，保留头图与失败占位的图片角色。
                    Button(action: activate) {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(CouliPlainButtonStyle())
                    .accessibilityHidden(true)
                }
                .accessibilityHint(Text(verbatim: actionTitle))
                .accessibilityAction { activate() }
                .accessibilityRemoveTraits(.isButton)
                .accessibilityAddTraits(.isImage)
        }
    }

    private var hint: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            if phase == .failed {
                Text(verbatim: texts.text("image.load_failed"))
            }
            Label {
                Text(verbatim: actionTitle)
            } icon: {
                Image(systemName: phase == .failed ? "arrow.clockwise" : "photo")
            }
        }
        .foregroundColor(CouliColor.textPrimary)
        .couliFont(.footnote)
        .padding(.vertical, CouliSpacing.s1)
        .padding(.horizontal, CouliSpacing.s2)
        .background(phase == .failed ? Color.clear : CouliColor.backgroundSurface,
                    in: RoundedRectangle(cornerRadius: CouliRadius.small))
    }

    private func activate() {
        if phase == .failed {
            phase = .loading
            attempt += 1
        } else if phase == .loaded {
            open?()
        }
    }
}

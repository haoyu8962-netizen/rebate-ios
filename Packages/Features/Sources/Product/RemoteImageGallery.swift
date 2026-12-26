import DesignSystem
import ProductSearch
import SwiftUI
import Trade

/// 可信网页的大图预览复用分享页的缩放、切图和失败重试，不展示额外分享或相册操作。
public struct RemoteImageGallery: View {
    private let urls: [URL]
    private let texts: SearchTexts
    private let onDismiss: () -> Void
    private let onPage: (Int) -> Void
    private let caption: ((Int) -> String)?
    @State private var current: Int
    @StateObject private var store: ShareImageStore

    public init(
        urls: [URL], index: Int, texts: SearchTexts, store: ShareImageStore,
        onPage: @escaping (Int) -> Void = { _ in }, caption: ((Int) -> String)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.urls = urls
        self.texts = texts
        self.onDismiss = onDismiss
        self.onPage = onPage
        self.caption = caption
        _current = State(initialValue: index)
        _store = StateObject(wrappedValue: store)
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            TabView(selection: $current) {
                ForEach(urls.indices, id: \.self) { index in
                    SharePreviewPage(texts: texts, store: store, index: index, current: current, onDismiss: onDismiss)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea(edges: .bottom)
            ZStack {
                Text(verbatim: texts.format(ProductShareKeys.previewPosition, [
                    "k": String(current + 1), "n": String(urls.count),
                ]))
                .couliFont(.body, weight: .couliSemibold, monospacedDigits: true)
                .accessibilityIdentifier("web.images.position")
                HStack {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark").couliHitTarget()
                    }
                    .accessibilityLabel(Text(verbatim: texts.text(ProductShareKeys.previewClose)))
                    .accessibilityIdentifier("web.images.close")
                    Spacer()
                }
            }
            .padding(.horizontal, CouliSpacing.s2)
            .padding(.top, CouliSpacing.s1)
            .foregroundColor(.white)
            .background(Color.black.opacity(0.6))
        }
        .overlay(alignment: .bottom) {
            if let caption {
                Text(verbatim: caption(current))
                    .couliFont(.body)
                    .foregroundColor(.white)
                    .padding(CouliSpacing.s2)
                    .background(Color.black.opacity(0.6), in: Capsule())
                    .padding(.bottom, CouliSpacing.s4)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("product.gallery.caption")
            }
        }
        .onAppear { store.preview(urls, at: current) }
        .onChange(of: current) {
            onPage($0)
            store.preview(urls, at: $0)
        }
        .onDisappear { store.cancel() }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, onDismiss)
        .accessibilityIdentifier("web.images")
    }
}

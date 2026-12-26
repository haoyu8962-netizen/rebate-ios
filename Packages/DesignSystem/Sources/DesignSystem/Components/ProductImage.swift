import SwiftUI

/// 契约 ProductCard.image（string | null，format uri）→ 可加载的地址。只接受 https（ATS 也只放行它）；
/// 字段缺失、为 null、空串、不是绝对 https 地址时返回 nil，页面显示占位底。
public enum ProductImageSource {
    public static func url(_ raw: Any?) -> URL? {
        guard let text = raw as? String, !text.isEmpty, let url = URL(string: text),
              ProductImageRequest.acceptable(url)
        else { return nil }
        return url
    }
}

/// 商品图的加载阶段（读屏值与测试核对用）。
public enum ProductImagePhase: String, Sendable {
    /// 没有图片地址（字段为空）。
    case none
    case loading
    case loaded
    case failed
}

/// 外层提供令牌图框；加载与失败保留占位。列表裁切铺满，详情 .fit 完整展示，命中内存直接出图。
public struct ProductImage: View {
    private let url: URL?
    private let contentMode: ContentMode
    private let onPhase: ((ProductImagePhase) -> Void)?
    private let placeholder: AnyView
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayed: Display?

    private struct Display {
        let key: ProductImageRequest
        let image: UIImage
    }

    public init(url: URL?, contentMode: ContentMode = .fill, onPhase: ((ProductImagePhase) -> Void)? = nil) {
        self.url = url
        self.contentMode = contentMode
        self.onPhase = onPhase
        placeholder = AnyView(Color.clear)
    }

    public init(url: URL?, contentMode: ContentMode, @ViewBuilder placeholder: () -> some View) {
        self.url = url
        self.contentMode = contentMode
        self.placeholder = AnyView(placeholder())
        onPhase = nil
    }

    public var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let request = request(for: size)
            let current = displayed?.key == request ? displayed?.image : nil
            let hit = current ?? request.flatMap { ProductImageLoader.shared.cached($0) }
            ZStack {
                if let hit {
                    Image(uiImage: hit).resizable().aspectRatio(contentMode: contentMode)
                        .frame(width: size.width, height: size.height)
                        .transition(.opacity)
                } else {
                    placeholder
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .task(id: request) { await load(request, hit: hit) }
        }
    }

    private func request(for size: CGSize) -> ProductImageRequest? {
        let longest = max(size.width, size.height) * scale
        guard size.width > 0, size.height > 0, longest.isFinite else { return nil }
        return ProductImageRequest(url, pixels: Int(min(2048, longest.rounded(.up))))
    }

    private func load(_ request: ProductImageRequest?, hit: UIImage?) async {
        guard !Task.isCancelled else { return }
        guard let request else {
            displayed = nil
            if url == nil {
                onPhase?(.none)
            }
            return
        }
        if let hit {
            displayed = Display(key: request, image: hit)
            onPhase?(.loaded)
            return
        }
        displayed = nil
        onPhase?(.loading)
        let image = await ProductImageLoader.shared.image(for: request)
        guard !Task.isCancelled else { return }
        guard let image else {
            onPhase?(.failed)
            return
        }
        let animation: Animation? = reduceMotion || !UIView.areAnimationsEnabled ? nil : .easeOut(duration: 0.16)
        withAnimation(animation) { displayed = Display(key: request, image: image) }
        onPhase?(.loaded)
    }
}

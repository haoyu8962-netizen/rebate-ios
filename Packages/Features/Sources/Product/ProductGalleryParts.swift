import DesignSystem
import ProductSearch
import SwiftUI

/// 仅在同一个详情里共用图片。返回通栏不重复下载，失败页等用户主动重试。
@MainActor
final class ProductGalleryFrames: ObservableObject {
    private enum Cell {
        case loading(Int), failed(Int), loaded(Image)
    }

    @Published private var cells: [Int: Cell] = [:]

    func image(_ index: Int) -> Image? {
        guard case let .loaded(photo) = cells[index] else { return nil }
        return photo
    }

    func phase(_ index: Int) -> ProductImagePhase {
        switch cells[index] {
        case .loaded: .loaded
        case .failed: .failed
        default: .loading
        }
    }

    func ticket(_ index: Int) -> Int? {
        switch cells[index] {
        case .none: 0
        case let .loading(token): token
        default: nil
        }
    }

    func finish(_ index: Int, ticket token: Int, photo: Image?) {
        guard ticket(index) == token else { return }
        cells[index] = photo.map(Cell.loaded) ?? .failed(token)
    }

    func retry(_ index: Int) {
        guard case let .failed(token) = cells[index] else { return }
        cells[index] = .loading(token + 1)
    }
}

/// TabView 会提前创建相邻页。只在停留的那一页挂系统加载器，切走后允许取消。
struct ProductGalleryLoad: View {
    let index: Int
    let url: URL
    @ObservedObject var frames: ProductGalleryFrames

    var body: some View {
        if let ticket = frames.ticket(index) {
            AsyncImage(url: url) { phase in
                switch phase {
                case let .success(image):
                    Color.clear.onAppear { frames.finish(index, ticket: ticket, photo: image) }
                case .failure:
                    Color.clear.onAppear { frames.finish(index, ticket: ticket, photo: nil) }
                default:
                    Color.clear
                }
            }
            .id(ticket)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
    }
}

/// 单图不套分页容器，避免和详情页的竖向滚动、系统返回手势竞争。
struct ProductGalleryPages<Page: View>: View {
    let count: Int
    @Binding var selection: Int
    @ViewBuilder let page: (Int) -> Page

    var body: some View {
        if count > 1 {
            TabView(selection: $selection) {
                ForEach(0..<count, id: \.self) { index in
                    page(index).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        } else if count == 1 {
            page(0)
        }
    }
}

struct ProductGalleryPosition: View {
    @Binding var index: Int
    let total: Int
    let texts: SearchTexts
    let fullScreen: Bool

    var body: some View {
        let values = ["index": "\(index + 1)", "total": "\(total)"]
        let label = texts.format("product.gallery.position", values)
        let name = texts.format("product.gallery.position.a11y", values)
        let identifier = fullScreen ? "product.gallery.viewer.position" : "product.gallery.position"
        let counter = Text(verbatim: label)
            .couliFont(fullScreen ? .body : .caption, weight: .couliSemibold, monospacedDigits: true)
            .foregroundStyle(.white)
            .padding(.horizontal, CouliSpacing.s2)
            .padding(.vertical, CouliSpacing.s1)
            .background(.black, in: Capsule())
            .couliHitTarget()
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityIdentifier(identifier)
            .couliProbe(identifier, role: "text", text: label)
        if total > 1 {
            counter.accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: index = min(total - 1, index + 1)
                case .decrement: index = max(0, index - 1)
                @unknown default: break
                }
            }
        } else {
            counter
        }
    }
}

struct ProductGalleryRetry: View {
    let texts: SearchTexts
    let fullScreen: Bool
    let retry: () -> Void

    var body: some View {
        let description = texts.text("image.load_failed")
        let action = texts.text(fullScreen ? "state.retry" : "image.tap_retry")
        let identifier = fullScreen ? "product.gallery.viewer.retry" : "product.gallery.retry"
        let prompt = Text(verbatim: action)
            .couliFont(.footnote, weight: .couliSemibold)
            .foregroundStyle(fullScreen ? Color.white : CouliColor.brandEmphasis)
        Button(action: retry) {
            ViewThatFits(in: .vertical) {
                VStack(spacing: CouliSpacing.s1) {
                    Text(verbatim: description)
                        .couliFont(.footnote)
                        .foregroundStyle(fullScreen ? Color.white : CouliColor.textSecondary)
                    prompt
                }
                prompt
            }
            .multilineTextAlignment(.center)
            .couliHitTarget()
        }
        .buttonStyle(CouliPlainButtonStyle(onBrand: fullScreen))
        .accessibilityLabel(Text(verbatim: description + PriceTerms.spokenPause + action))
        .accessibilityIdentifier(identifier)
        .couliProbe(identifier, role: "button", text: action)
    }
}

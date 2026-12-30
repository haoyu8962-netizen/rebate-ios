import DesignSystem
import ProductSearch
import SwiftUI

/// 预览和详情共用页码。顶部和底部独立布局，缩放后的图片也不会盖住关闭、页码或图名。
struct ProductGalleryViewer: View {
    let urls: [URL]
    @ObservedObject var frames: ProductGalleryFrames
    @Binding var index: Int
    let imageLabel: String
    let texts: SearchTexts

    @Environment(\.dismiss) private var dismiss
    @AccessibilityFocusState private var closeFocused: Bool

    private var caption: String {
        index == 0 ? texts.text("image.name.main") : texts.format("image.name.other_n", ["n": "\(index + 1)"])
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ProductGalleryPages(count: urls.count, selection: $index) { page in
                GalleryViewerPage(
                    frames: frames, url: urls[page], page: page, current: index, imageLabel: imageLabel, texts: texts
                ) {
                    dismiss()
                }
                .accessibilityHidden(page != index)
            }
            .clipped()
            Text(verbatim: caption)
                .couliFont(.body)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .padding(CouliSpacing.s3)
                .accessibilityIdentifier("product.gallery.caption")
                .couliProbe("product.gallery.caption", role: "text", text: caption)
        }
        .foregroundStyle(.white)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { dismiss() }
        .accessibilityIdentifier("product.gallery.viewer")
        .onAppear { closeFocused = true }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .couliFont(.title, weight: .couliSemibold)
                    .couliHitTarget()
            }
            .buttonStyle(CouliPlainButtonStyle(onBrand: true))
            .accessibilityLabel(Text(verbatim: texts.text("external_page.close")))
            .accessibilityIdentifier("product.gallery.close")
            .accessibilityFocused($closeFocused)
            .keyboardShortcut(.cancelAction)
            Spacer(minLength: 0)
            ProductGalleryPosition(index: $index, total: urls.count, texts: texts, fullScreen: true)
            Spacer(minLength: 0)
        }
        .padding(.trailing, CouliHitTarget.minimum)
        .padding(.horizontal, CouliSpacing.s2)
        .padding(.top, CouliSpacing.s1)
    }
}

/// 与分享大图相同的双击、捏合和下滑关闭。图片停在原始大小时让 TabView 接管横滑。
private struct GalleryViewerPage: View {
    @ObservedObject var frames: ProductGalleryFrames
    let url: URL
    let page: Int
    let current: Int
    let imageLabel: String
    let texts: SearchTexts
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var pan: CGSize = .zero
    @GestureState private var pull: CGFloat = 0
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var fitted: CGSize = .zero
    @State private var container: CGSize = .zero

    private var zoomed: Bool {
        scale > 1
    }

    var body: some View {
        ZStack {
            if let image = frames.image(page) {
                zoomable(image)
            } else if frames.phase(page) == .failed {
                ProductGalleryRetry(texts: texts, fullScreen: true) {
                    if current == page {
                        frames.retry(page)
                    }
                }
            } else {
                ProgressView().tint(.white)
            }
            if page == current {
                ProductGalleryLoad(index: page, url: url, frames: frames)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(GeometryReader { geometry in
            Color.clear
                .onAppear { container = geometry.size }
                .onChange(of: geometry.size) { size in
                    container = size
                    reset()
                }
        })
        .offset(y: reduceMotion ? 0 : pull)
        .contentShape(Rectangle())
        .simultaneousGesture(zoomed ? nil : pullToClose)
        .onChange(of: current) {
            if page != $0 {
                reset()
            }
        }
        .onDisappear(perform: reset)
        .clipped()
    }

    private func zoomable(_ image: Image) -> some View {
        let activeScale = min(4, max(1, scale * pinch))
        let action = texts.text(zoomed ? "product.gallery.restore" : "product.gallery.zoom")
        return image.resizable()
            .scaledToFit()
            .background(GeometryReader { geometry in
                Color.clear
                    .onAppear { fitted = geometry.size }
                    .onChange(of: geometry.size) { fitted = $0 }
            })
            .scaleEffect(activeScale)
            .offset(clamped(delta: pan, scale: activeScale))
            .gesture(magnify)
            .highPriorityGesture(zoomed ? move : nil)
            .onTapGesture(count: 2, perform: toggleZoom)
            .accessibilityLabel(Text(verbatim: imageLabel))
            .accessibilityHint(Text(verbatim: action))
            .accessibilityAction { toggleZoom() }
            .accessibilityAction(named: Text(verbatim: action), toggleZoom)
            .accessibilityIdentifier("product.gallery.viewer.image")
    }

    private var magnify: some Gesture {
        MagnificationGesture()
            .updating($pinch) { value, state, _ in state = value }
            .onEnded { value in
                let next = min(4, max(1, scale * value))
                offset = clamped(delta: .zero, scale: next)
                scale = next
            }
    }

    private var move: some Gesture {
        DragGesture()
            .updating($pan) { value, state, _ in state = value.translation }
            .onEnded { offset = clamped(delta: $0.translation, scale: scale) }
    }

    private var pullToClose: some Gesture {
        DragGesture(minimumDistance: CouliSpacing.s4)
            .updating($pull) { value, state, _ in
                let delta = value.translation
                state = delta.height > abs(delta.width) ? delta.height : 0
            }
            .onEnded { value in
                let delta = value.translation
                if delta.height > max(CouliHitTarget.minimum, container.height / 5), delta.height > abs(delta.width) {
                    close()
                }
            }
    }

    private func clamped(delta: CGSize, scale: CGFloat) -> CGSize {
        let horizontal = max(0, (fitted.width * scale - container.width) / 2)
        let vertical = max(0, (fitted.height * scale - container.height) / 2)
        return CGSize(
            width: min(horizontal, max(-horizontal, offset.width + delta.width)),
            height: min(vertical, max(-vertical, offset.height + delta.height))
        )
    }

    private func toggleZoom() {
        withAnimation(reduceMotion ? nil : .easeInOut) {
            if zoomed {
                reset()
            } else {
                scale = 2.5
            }
        }
    }

    private func reset() {
        scale = 1
        offset = .zero
    }
}

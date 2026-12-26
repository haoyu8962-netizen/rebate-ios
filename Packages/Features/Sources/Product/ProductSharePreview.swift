import DesignSystem
import ProductSearch
import SwiftUI
import Trade
import UIKit

/// 大图预览（APP-13s F4，未定稿的推荐默认，集中在这一处便于改口）：全屏黑底，左上【关闭】，顶部居中「k / N」，左右滑切换，
/// 双指缩放、双击放大、未放大时下滑关闭；
/// 范围是全部素材、与网格同序；右上角序号圈可在预览里勾选 / 取消并显示该图的分享序号；单张加载失败显示可重试状态。
/// 图片取自本页图片缓存（与网格、系统分享同一份字节）；只看大图不发任何请求、不新建分享、不交接。关闭回到原页面原滚动位置，
/// 选择、序号、已编辑文案都在执行器里，不随预览变化。
struct ProductSharePreview: View {
    @ObservedObject var config: ProductSharePageConfig
    @ObservedObject var controller: ShareController
    /// 序号圈的可选状态跟着这一格的加载结果变。
    @ObservedObject var store: ShareImageStore

    init(config: ProductSharePageConfig, controller: ShareController) {
        self.config = config
        self.controller = controller
        store = controller.images
    }

    private var texts: SearchTexts {
        config.texts
    }

    var body: some View {
        let materials = controller.materials?.materials ?? []
        let current = controller.previewIndex ?? 0
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: Binding(get: { controller.previewIndex ?? 0 }, set: { controller.showPreview($0) })) {
                ForEach(materials) { material in
                    SharePreviewPage(texts: texts, store: store, index: material.index, current: current) {
                        controller.closePreview()
                    }
                    .tag(material.index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) {
            topBar(current: current, total: materials.count)
        }
        .safeAreaInset(edge: .bottom) {
            ProductShareSave(config: config, preview: current)
                .frame(maxWidth: ProductLayout.maxContentWidth)
                .padding(.horizontal, CouliSpacing.s4)
                .padding(.bottom, CouliSpacing.s2)
        }
        .couliToast($config.toast)
        .accessibilityElement(children: .contain)
        // 读屏双指 Z 字（escape）同样关闭。
        .accessibilityAction(.escape) {
            controller.closePreview()
        }
        .accessibilityIdentifier("share.preview")
    }

    private func topBar(current: Int, total: Int) -> some View {
        let number = controller.selection.number(of: current)
        return ZStack {
            Text(verbatim: texts.format(ProductShareKeys.previewPosition, ["k": "\(current + 1)", "n": "\(total)"]))
                .couliFont(.body, weight: .couliSemibold, monospacedDigits: true)
                .foregroundColor(.white)
                .accessibilityIdentifier("share.preview.position")
            HStack {
                Button {
                    controller.closePreview()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: CouliComponentMetric.iconDefault * 0.8, weight: .semibold))
                        .foregroundColor(.white)
                        .couliHitTarget()
                }
                .accessibilityLabel(Text(verbatim: texts.text(ProductShareKeys.previewClose)))
                .accessibilityIdentifier("share.preview.close")
                Spacer()
                Button {
                    controller.toggleImage(current)
                } label: {
                    // 大图预览的顶栏固定是黑底。序号沿用深色方案，不再叠加缩略图上的分隔环。
                    ShareOrderBadge(number: number, enabled: store.isLoaded(current) || number != nil, onImage: false)
                        .environment(\.colorScheme, .dark)
                        .couliHitTarget()
                }
                .disabled(!store.isLoaded(current) && number == nil)
                .accessibilityLabel(Text(verbatim: texts.text(ProductShareKeys.imageSelect)))
                .accessibilityValue(Text(verbatim: number.map {
                    texts.format(ProductShareKeys.imageSelected, ["n": "\($0)"])
                } ?? ""))
                .accessibilityAddTraits(number != nil ? .isSelected : [])
                .accessibilityIdentifier("share.preview.select")
            }
        }
        .padding(.horizontal, CouliSpacing.s2)
        .padding(.top, CouliSpacing.s1)
    }
}

/// 预览里的一页：加载成功完整显示（fit），可双指缩放、双击放大 / 还原，放大后单指拖动查看；未放大时下滑关闭（界面规则 ios.md §1
/// 「大图预览」）。加载中转圈；失败显示说明与【重试】（只重取这一张）。翻到别的页时缩放复位。
/// 放大后的拖动限制在图片边缘以内（图不会被拖出屏幕），且优先于左右翻页；要翻页先双击或捏回原大小。
struct SharePreviewPage: View {
    /// 缩放范围与双击放大的倍数（行为常量，不是视觉令牌）。
    private static let minScale: CGFloat = 1
    private static let maxScale: CGFloat = 4
    private static let doubleTapScale: CGFloat = 2.5
    /// 下滑超过这个距离（pt）松手即关闭；不到则弹回。
    private static let dismissDistance: CGFloat = 120

    let texts: SearchTexts
    @ObservedObject var store: ShareImageStore
    let index: Int
    /// 预览当前停在哪一页；不是本页时复位缩放（翻页后相邻页可能仍被缓存、不触发 onDisappear）。
    let current: Int
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 已落定的缩放与平移；手势进行中的增量另记，松手再并入。
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var pan: CGSize = .zero
    /// 未放大时的下滑位移（只取向下的竖向分量）。用 GestureState：手势被翻页接管而取消时也会自动归零，不会卡在半路。
    @GestureState(resetTransaction: Transaction(animation: .easeOut)) private var pullDown: CGFloat = 0
    /// 本页可用区域与图片按 fit 摆放后的大小，用来把拖动限制在图片边缘以内。
    @State private var container: CGSize = .zero
    @State private var fitted: CGSize = .zero

    private var label: String {
        texts.format(ProductShareKeys.imageLabel, ["k": "\(index + 1)"])
    }

    private var zoomed: Bool {
        scale > Self.minScale
    }

    var body: some View {
        Group {
            switch store.state(index) {
            case .loaded:
                if let image = store.image(index) as? UIImage {
                    zoomableImage(image)
                }
            case .loading:
                ProgressView()
                    .tint(.white)
                    .accessibilityHidden(true)
            case .failed:
                VStack(spacing: CouliSpacing.s3) {
                    Text(verbatim: texts.text(ProductShareKeys.imageFailed))
                        .couliFont(.footnote)
                        .foregroundColor(.white)
                    CouliButton(texts.text(ProductShareKeys.retry), kind: .secondary, size: .compact) {
                        store.retry(index)
                    }
                    .accessibilityIdentifier("share.preview.retry")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { container = proxy.size }
                .onChange(of: proxy.size) { container = $0 }
        })
        .offset(y: pullDown)
        .contentShape(Rectangle())
        // 下滑关闭与 TabView 左右翻页同时识别：只在未放大、竖向为主且向下时跟手，横滑仍交给翻页。
        .simultaneousGesture(zoomed ? nil : dismissDrag)
        .onChange(of: current) { now in
            if now != index {
                reset()
            }
        }
        .onDisappear(perform: reset)
        .accessibilityIdentifier("share.preview.page.\(index)")
    }

    private func zoomableImage(_ image: UIImage) -> some View {
        let liveScale = min(max(scale * pinch, Self.minScale), Self.maxScale)
        let live = clamped(offset.moved(by: pan), scale: liveScale)
        return Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { fitted = proxy.size }
                    .onChange(of: proxy.size) { fitted = $0 }
            })
            .scaleEffect(liveScale)
            .offset(live)
            .gesture(magnify)
            // 放大后单指拖动看细节，且优先于左右翻页；未放大时不挂，免得挡住翻页。
            .highPriorityGesture(zoomed ? panDrag : nil)
            .onTapGesture(count: 2) {
                animate(.easeInOut) {
                    if zoomed {
                        reset()
                    } else {
                        scale = Self.doubleTapScale
                    }
                }
            }
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityAddTraits(.isImage)
    }

    private var magnify: some Gesture {
        MagnificationGesture()
            .updating($pinch) { value, state, _ in
                state = value
            }
            .onEnded { value in
                let next = min(max(scale * value, Self.minScale), Self.maxScale)
                animate(.easeOut) {
                    scale = next
                    offset = next <= Self.minScale ? .zero : clamped(offset, scale: next)
                }
            }
    }

    private var panDrag: some Gesture {
        DragGesture()
            .updating($pan) { value, state, _ in
                state = value.translation
            }
            .onEnded { value in
                offset = clamped(offset.moved(by: value.translation), scale: scale)
            }
    }

    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: CouliSpacing.s4)
            .updating($pullDown) { value, state, _ in
                let vertical = value.translation.height
                state = vertical > 0 && abs(vertical) > abs(value.translation.width) ? vertical : 0
            }
            .onEnded { value in
                let vertical = value.translation.height
                if vertical > Self.dismissDistance, abs(vertical) > abs(value.translation.width) {
                    onDismiss()
                }
            }
    }

    /// 平移上限：放大后图片超出可用区域的那一半；图片没超出的方向不能移动。
    private func clamped(_ proposed: CGSize, scale: CGFloat) -> CGSize {
        let limitX = max(0, (fitted.width * scale - container.width) / 2)
        let limitY = max(0, (fitted.height * scale - container.height) / 2)
        return CGSize(
            width: min(max(proposed.width, -limitX), limitX),
            height: min(max(proposed.height, -limitY), limitY)
        )
    }

    /// 系统「减弱动态效果」打开时不做缩放 / 复位动画。
    private func animate(_ animation: Animation, _ body: () -> Void) {
        if reduceMotion {
            body()
        } else {
            withAnimation(animation, body)
        }
    }

    private func reset() {
        scale = Self.minScale
        offset = .zero
    }
}

private extension CGSize {
    func moved(by delta: CGSize) -> CGSize {
        CGSize(width: width + delta.width, height: height + delta.height)
    }
}

/// 直接读本页文案与已加载图片，预览本身不发请求、不写临时文件，也不会调起分享面板。
struct ShareRecipientPreview: View {
    let texts: SearchTexts
    let content: RecipientContent
    @ObservedObject var images: ShareImageStore
    let move: (Int, Int) -> Void

    var body: some View {
        DisclosureGroup(texts.text(ProductShareKeys.recipient)) {
            VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                Text(verbatim: content.text).couliFont(.body)
                    .foregroundColor(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(Array(content.order.enumerated()), id: \.element) { position, index in
                    if let image = images.image(index) as? UIImage {
                        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                            Image(uiImage: image).resizable().scaledToFit()
                                .frame(maxHeight: 190)
                                .clipShape(RoundedRectangle(cornerRadius: CouliRadius.card))
                                .accessibilityLabel(texts.format(ProductShareKeys.imageLabel, ["k": "\(position + 1)"]))
                            if content.order.count > 1 {
                                CouliFlowLayout(horizontalSpacing: CouliSpacing.s1, verticalSpacing: CouliSpacing.s1) {
                                    Text(verbatim: "\(position + 1) / \(content.order.count)").couliFont(.footnote)
                                    CouliButton(
                                        texts.text(ProductShareKeys.moveUp),
                                        kind: .text,
                                        size: .compact,
                                        isEnabled: position > 0
                                    ) {
                                        move(index, -1)
                                    }
                                    CouliButton(texts.text(ProductShareKeys.moveDown), kind: .text, size: .compact,
                                                isEnabled: position + 1 < content.order.count) { move(index, 1) }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.top, CouliSpacing.s2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tint(CouliColor.brandEmphasis)
        .couliCard()
        .accessibilityIdentifier("share.recipient")
    }
}

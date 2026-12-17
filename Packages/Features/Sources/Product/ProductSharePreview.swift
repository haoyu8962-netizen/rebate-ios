import DesignSystem
import ProductSearch
import SwiftUI
import Trade
import UIKit

/// 大图预览（APP-13s F4，未定稿的推荐默认，集中在这一处便于改口）：全屏黑底，左上【关闭】，顶部居中「k / N」，左右滑切换；
/// 范围是全部素材、与网格同序；右上角序号圈可在预览里勾选 / 取消并显示该图的分享序号；单张加载失败显示可重试状态。
/// 图片取自本页图片缓存（与网格、系统分享同一份字节）；只看大图不发任何请求、不新建分享、不交接。关闭回到原页面原滚动位置，
/// 选择、序号、已编辑文案都在执行器里，不随预览变化。
struct ProductSharePreview: View {
    let config: ProductSharePageConfig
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
                    SharePreviewPage(texts: texts, store: store, index: material.index)
                        .tag(material.index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) {
            topBar(current: current, total: materials.count)
        }
        .accessibilityElement(children: .contain)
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
                    ShareOrderBadge(number: number, enabled: store.isLoaded(current) || number != nil)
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

/// 预览里的一页：加载成功完整显示（fit）；加载中转圈；失败显示说明与【重试】（只重取这一张）。
private struct SharePreviewPage: View {
    let texts: SearchTexts
    @ObservedObject var store: ShareImageStore
    let index: Int

    private var label: String {
        texts.format(ProductShareKeys.imageLabel, ["k": "\(index + 1)"])
    }

    var body: some View {
        Group {
            switch store.state(index) {
            case .loaded:
                if let image = store.image(index) as? UIImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .accessibilityLabel(Text(verbatim: label))
                        .accessibilityAddTraits(.isImage)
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
        .accessibilityIdentifier("share.preview.page.\(index)")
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

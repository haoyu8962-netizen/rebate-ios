import DesignSystem
import ProductSearch
import SwiftUI
import Trade
import UIKit

/// 分享页已生成时的内容。编辑器被动关闭时保留同一页草稿。
struct ProductShareContent: View {
    let config: ProductSharePageConfig
    @ObservedObject var controller: ShareController
    let materials: ShareMaterials
    @State private var resumedFromBar = false
    @AccessibilityFocusState private var editFocused: Bool
    @AccessibilityFocusState private var resumeFocused: Bool
    @State private var confirmLeave = false

    private var texts: SearchTexts {
        config.texts
    }

    var body: some View {
        ScrollViewReader { proxy in
            page
                .sheet(isPresented: editorPresented, onDismiss: { restoreFocus(proxy) }, content: {
                    ShareCopyEditorSheet(texts: texts, controller: controller, materials: materials)
                })
        }
        .background {
            if controller.hasDraft, !controller.editing {
                ShareDraftBackHandler { confirmLeave = true }
            }
        }
        .alert(Text(verbatim: texts.text(ProductShareKeys.leave)), isPresented: $confirmLeave) {
            Button(role: .cancel) {} label: {
                Text(verbatim: texts.text(ProductShareKeys.stay))
            }
            Button(role: .destructive) {
                controller.cancelEdit()
                config.onBack()
            } label: {
                Text(verbatim: texts.text(ProductShareKeys.discardExit))
            }
        } message: {
            Text(verbatim: texts.text(ProductShareKeys.leaveDetail))
        }
    }

    private var editorPresented: Binding<Bool> {
        Binding(get: { controller.editing }, set: { presented in
            if !presented {
                controller.pauseEdit()
            }
        })
    }

    private func restoreFocus(_ proxy: ScrollViewProxy) {
        guard controller.phase == .ready, controller.materials != nil else { return }
        if resumedFromBar, controller.hasDraft {
            resumeFocused = true
        } else {
            if resumedFromBar {
                proxy.scrollTo("share.copy", anchor: .top)
            }
            editFocused = true
        }
        resumedFromBar = false
    }

    private var page: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                    VStack(alignment: .leading, spacing: 0) {
                        summary
                        if let promo = promoText {
                            ShareEstPromoBanner(text: promo, note: texts.text(ProductShareKeys.estPromoNote))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous))
                    .couliShadow(.card)
                    ShareCopySection(
                        config: config,
                        controller: controller,
                        materials: materials,
                        editFocus: $editFocused
                    )
                    .id("share.copy")
                    if !materials.materials.isEmpty {
                        ShareImagesSection(config: config, controller: controller, store: controller.images)
                    }
                    if let content = controller.recipientPreview {
                        ShareRecipientPreview(texts: texts, content: content, images: controller.images,
                                              move: controller.moveImage)
                    }
                }
                .frame(maxWidth: ProductLayout.maxContentWidth)
                .padding(.top, CouliSpacing.s2)
                .padding(.horizontal, CouliSpacing.s4)
                .padding(.bottom, CouliSpacing.s4)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("share.scroll")
            bottomBar
        }
    }

    /// 预估推广收益（est_promo，只在本页给分享者看；金额为 0 或异常不显示）。
    private var promoText: String? {
        guard let promo = materials.estPromo,
              let amount = CouliFormat.rebateRange(minFen: promo.minFen, maxFen: promo.maxFen)
        else { return nil }
        return texts.format(ProductShareKeys.estPromo, ["amount": amount])
    }

    /// 商品摘要：详情交来的卡片按本端商品卡映射取平台标签、标题与价格；没有卡片时只写平台与文案标题段。
    @ViewBuilder private var summary: some View {
        let platform = controller.request.platform
        if let product = config.product {
            let mapping = ProductCardMapper.map(product, texts: texts.text)
            ShareProductSummary(
                imageURL: ProductImageSource.url(product["image"]), platformName: mapping.data.platformName,
                platformCode: mapping.data.platformCode, title: mapping.data.title, price: mapping.data.price,
                priceUnavailableText: mapping.data.priceUnavailableText
            )
            .accessibilityIdentifier("share.summary")
        } else {
            ShareProductSummary(
                imageURL: nil, platformName: texts.text(ProductCardKeys.platform(platform)), platformCode: platform,
                title: materials.parts[.title] ?? "", price: nil
            )
            .accessibilityIdentifier("share.summary")
        }
    }

    /// 有未应用草稿时，底栏只有继续编辑。选图和上一次确认的预览仍然可用。
    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            if controller.hasDraft {
                CouliButton(texts.text(ProductShareKeys.resumeAction), fillsWidth: true) {
                    resumedFromBar = true
                    controller.beginEdit()
                }
                .accessibilityIdentifier("share.copy.resume")
                .accessibilityFocused($resumeFocused)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: CouliSpacing.s2) { secondaryButtons }
                    VStack(spacing: CouliSpacing.s2) { secondaryButtons }
                }
                CouliButton(
                    texts.text(ProductShareKeys.systemShare), isEnabled: controller.canAct && controller.handoff == nil,
                    fillsWidth: true, leadingIcon: .share
                ) {
                    config.share()
                }
                .accessibilityIdentifier("share.share")
            }
        }
        .frame(maxWidth: ProductLayout.maxContentWidth)
        .padding(.top, CouliSpacing.s3)
        .padding(.horizontal, CouliSpacing.s4)
        .padding(.bottom, CouliSpacing.s2)
        .frame(maxWidth: .infinity)
        .background(
            CouliColor.backgroundSurface
                .overlay(alignment: .top) {
                    Rectangle().fill(CouliColor.borderSubtle).frame(height: CouliComponentMetric.controlBorderWidth)
                }
                .ignoresSafeArea(edges: .bottom)
        )
    }

    @ViewBuilder private var secondaryButtons: some View {
        CouliButton(
            texts.text(materials.tpwd != nil ? ProductShareKeys.copyTpwdOnly : ProductShareKeys.copyLinkOnly),
            kind: .secondary, isEnabled: controller.canAct, fillsWidth: true, mutedWhenDisabled: true,
            leadingIcon: .link
        ) {
            config.copy(controller.code)
        }
        .accessibilityIdentifier("share.copyCode")
        CouliButton(texts.text(ProductShareKeys.copyText), kind: .secondary, isEnabled: controller.canAct,
                    fillsWidth: true, mutedWhenDisabled: true, leadingIcon: .copy) {
            config.copy(controller.text)
        }
        .accessibilityIdentifier("share.copyText")
    }
}

/// 预估推广收益提示条（只在本页；不进文案、图片）。
private struct ShareEstPromoBanner: View {
    let text: String
    let note: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s2) {
            CouliIconView(.clock, size: CouliComponentMetric.iconMedium, relativeTo: .footnote)
                .foregroundColor(CouliColor.brandEmphasis)
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                Text(verbatim: text)
                    .couliFont(.body, weight: .couliSemibold, monospacedDigits: true)
                    .foregroundColor(CouliColor.brandEmphasis)
                    .fixedSize(horizontal: false, vertical: true)
                if !note.isEmpty {
                    Text(verbatim: note)
                        .couliFont(.caption)
                        .foregroundColor(CouliColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(CouliSpacing.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CouliColor.brandSubtle)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("share.estPromo")
    }
}

/// 商品图（ShareMaterialPicker）：标题行（「商品图」「已选 n / N」【全选】/【取消全选】）→ 素材网格 → 说明。点格子开大图，点序号圈勾选。
private struct ShareImagesSection: View {
    let config: ProductSharePageConfig
    @ObservedObject var controller: ShareController
    @ObservedObject var store: ShareImageStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var texts: SearchTexts {
        config.texts
    }

    var body: some View {
        let materials = controller.materials?.materials ?? []
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s2) {
                Text(verbatim: texts.text(ProductShareKeys.imagesTitle))
                    .couliFont(.body, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: texts.format(ProductShareKeys.imagesSelected, [
                    "n": "\(controller.selection.order.count)", "total": "\(materials.count)",
                ]))
                .couliFont(.caption, monospacedDigits: true)
                .foregroundColor(CouliColor.textSecondary)
                .accessibilityIdentifier("share.selected")
                Spacer(minLength: CouliSpacing.s2)
                let full = isFull(materials)
                CouliButton(texts.text(full ? ProductShareKeys.deselectAll : ProductShareKeys.selectAll),
                            kind: .text, size: .compact,
                            isEnabled: full || materials.contains { store.isLoaded($0.index) }) {
                    if full {
                        deselectAll()
                    } else {
                        controller.selectAll()
                    }
                }
                .accessibilityIdentifier("share.selectAll")
            }
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: CouliSpacing.s2),
                    count: dynamicTypeSize >= .accessibility1 ? 2 : 3
                ),
                spacing: CouliSpacing.s2
            ) {
                ForEach(materials) { material in
                    ShareMaterialCell(texts: texts, controller: controller, store: store, material: material)
                }
            }
            Text(verbatim: texts.text(ProductShareKeys.imagesNote))
                .couliFont(.caption)
                .foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .couliCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("share.images")
    }

    /// 选满：【全选】只管已加载好的图，已加载好的都已选（且至少选了一张）即算选满，按钮换成【取消全选】（界面规则 L2）。
    private func isFull(_ materials: [ShareMaterial]) -> Bool {
        !controller.selection.isEmpty
            && materials.allSatisfy { !store.isLoaded($0.index) || controller.selection.contains($0.index) }
    }

    /// 【取消全选】：逐张取消已选（走与点序号圈相同的入口，不另开执行器接口）。
    private func deselectAll() {
        for index in controller.selection.order {
            controller.toggleImage(index)
        }
    }
}

/// 一格素材（网格）：图片取自本页图片缓存（与系统分享交出去的是同一份字节）。
struct ShareMaterialCell: View {
    let texts: SearchTexts
    @ObservedObject var controller: ShareController
    @ObservedObject var store: ShareImageStore
    let material: ShareMaterial

    var body: some View {
        let index = material.index
        let number = controller.selection.number(of: index)
        ShareMaterialTile(
            image: store.image(index) as? UIImage, state: ShareMaterialImageState(store.state(index)),
            number: number,
            posterLabel: material.isPoster ? texts.text(ProductShareKeys.poster) : nil,
            accessibilityLabel: texts.format(ProductShareKeys.imageLabel, ["k": "\(index + 1)"]),
            selectLabel: texts.text(ProductShareKeys.imageSelect),
            selectedValue: number.map { texts.format(ProductShareKeys.imageSelected, ["n": "\($0)"]) },
            retryLabel: texts.text(ProductShareKeys.retry),
            identifier: "share.tile.\(index)",
            onOpen: { controller.openPreview(index) },
            onToggle: { controller.toggleImage(index) },
            onRetry: { store.retry(index) }
        )
    }
}

extension ShareMaterialImageState {
    init(_ state: ShareImageStore.State) {
        switch state {
        case .loading: self = .loading
        case .loaded: self = .loaded
        case .failed: self = .failed
        }
    }
}

import SwiftUI
import UIKit

// MARK: - 分享页业务组件（APP-13s；规格 app-product-share §2：ShareMaterialPicker、ShareCopyEditor 的组成件）

/// 分享序号圈（素材格与大图预览右上角共用）：选中为品牌实底 + 分享序号（1、2…），未选为实色底 + 描边空圈（不可选时换禁用底色）。只画图、读屏隐藏，
/// 交互与读屏名由外层按钮给。
public struct ShareOrderBadge: View {
    /// 基准直径（未缩放）。
    public static let baseSize: CGFloat = 22

    private let number: Int?
    private let enabled: Bool
    private let onImage: Bool
    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = ShareOrderBadge.baseSize

    /// - Parameter number: 分享序号；nil = 未选。
    public init(number: Int?, enabled: Bool = true, onImage: Bool = true) {
        self.number = number
        self.onImage = onImage
        self.enabled = enabled
    }

    public var body: some View {
        ZStack {
            if let number {
                // 小号序号同时变换字色和品牌底色，深浅外观下都要与图片分开。
                Circle().fill(CouliColor.brandEmphasis)
                    .overlay {
                        if onImage {
                            Circle().strokeBorder(CouliColor.backgroundSurface, lineWidth: CouliCheckGlyph.strokeWidth)
                        }
                    }
                Text(verbatim: "\(number)")
                    .couliFont(.caption, weight: .couliBold, monospacedDigits: true)
                    .foregroundColor(CouliColor.backgroundSurface)
                    .lineLimit(1)
                    .padding(2)
            } else {
                // 禁用态用实色令牌，不降透明度（界面规则 §4「颜色」、V-11；与 AgreementCheck 未勾禁用同色）。
                Circle().fill(enabled ? CouliColor.backgroundSurface : CouliColor.backgroundMuted)
                Circle().strokeBorder(CouliColor.borderControl, lineWidth: CouliCheckGlyph.strokeWidth)
            }
        }
        .frame(width: size, height: size)
        .background {
            if onImage {
                Circle().fill(CouliColor.backgroundSurface).couliShadow(.card)
            }
        }
        .accessibilityHidden(true)
    }
}

/// 一格素材的显示状态（网格与预览共用）。
public enum ShareMaterialImageState: Sendable, Equatable {
    case loading
    case loaded
    case failed
}

/// 素材格（ProductShare-v2「商品图」网格的一格）：正方形，图片铺满裁切；加载中显示占位底与转圈，失败显示可点的重试；
/// 海报格左下角「含二维码」；右上角分享序号圈。整格点开大图，序号圈单独点（命中区 ≥ 44）勾选 / 取消。
public struct ShareMaterialTile: View {
    private let image: UIImage?
    private let state: ShareMaterialImageState
    private let number: Int?
    private let posterLabel: String?
    private let accessibilityLabel: String
    private let selectLabel: String
    private let selectedValue: String?
    private let retryLabel: String
    private let identifier: String?
    private let onOpen: () -> Void
    private let onToggle: () -> Void
    private let onRetry: () -> Void

    /// - Parameters:
    ///   - number: 分享序号（nil = 未选）。
    ///   - posterLabel: 海报格的角标文字（「含二维码」）；非海报 nil。
    ///   - accessibilityLabel: 整格读屏名（「第 k 张商品图」）。
    ///   - selectLabel: 序号圈的读屏名（「选择」）。
    ///   - selectedValue: 已选时的读屏值（「已选，第 n 张」）；未选 nil。
    ///   - identifier: UI 测试标识：整格用它，序号圈用它加「.select」。
    public init(
        image: UIImage?, state: ShareMaterialImageState, number: Int?, posterLabel: String? = nil,
        accessibilityLabel: String, selectLabel: String, selectedValue: String?, retryLabel: String,
        identifier: String? = nil,
        onOpen: @escaping () -> Void, onToggle: @escaping () -> Void, onRetry: @escaping () -> Void
    ) {
        self.identifier = identifier
        self.image = image
        self.state = state
        self.number = number
        self.posterLabel = posterLabel
        self.accessibilityLabel = accessibilityLabel
        self.selectLabel = selectLabel
        self.selectedValue = selectedValue
        self.retryLabel = retryLabel
        self.onOpen = onOpen
        self.onToggle = onToggle
        self.onRetry = onRetry
    }

    /// 命中区比「圈 + 距格边 4」多出的一半：命中区中心与圈心重合时，命中区右上角伸出格子的距离。
    private static var hitOverflow: CGFloat {
        CouliHitTarget.minimum / 2 - CouliSpacing.s1 - ShareOrderBadge.baseSize / 2
    }

    public var body: some View {
        Button(action: state == .failed ? onRetry : onOpen) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay(content)
                .clipShape(RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous)
                        .strokeBorder(
                            number == nil ? CouliColor.borderSubtle : CouliColor.brandPrimary,
                            lineWidth: number == nil ? CouliComponentMetric.controlBorderWidth : 2
                        )
                )
                .overlay(alignment: .bottomLeading) {
                    if let posterLabel {
                        Text(verbatim: posterLabel)
                            .couliFont(.caption)
                            .foregroundColor(CouliColor.textPrimary)
                            .padding(.horizontal, CouliSpacing.s1)
                            .background(CouliColor.backgroundSurface.opacity(0.9))
                            .clipShape(RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous))
                            .padding(CouliSpacing.s1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
        .accessibilityLabel(Text(verbatim: state == .failed
                ? accessibilityLabel + PriceTerms.spokenPause + retryLabel : accessibilityLabel))
        .accessibilityValue(Text(verbatim: selectedValue ?? ""))
        .accessibilityIdentifier(identifier ?? "")
        .overlay(alignment: .topTrailing) {
            // 序号圈的命中区（≥ 44）以圈为中心、向格外对称溢出，不盖住格子中部（点格子中部开大图）
            Button(action: onToggle) {
                ShareOrderBadge(number: number, enabled: state == .loaded || number != nil)
                    .frame(width: CouliHitTarget.minimum, height: CouliHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .offset(x: Self.hitOverflow, y: -Self.hitOverflow)
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
            .disabled(state != .loaded && number == nil)
            .accessibilityLabel(Text(verbatim: selectLabel))
            .accessibilityValue(Text(verbatim: selectedValue ?? ""))
            .accessibilityAddTraits(number != nil ? .isSelected : [])
            .accessibilityIdentifier(identifier.map { $0 + ".select" } ?? "")
        }
    }

    private var content: some View {
        ZStack {
            CouliColor.backgroundPlaceholder
            switch state {
            case .loaded:
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            case .loading:
                ProgressView().accessibilityHidden(true)
            case .failed:
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: CouliComponentMetric.iconDefault * 0.8))
                    .foregroundColor(CouliColor.textSecondary)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// 商品摘要（ProductShare-v2 顶部第二块）：左图、右侧平台标签 + 标题（两行）与价格（主价 + 副行）。价格不可用时只写提示句。
public struct ShareProductSummary: View {
    private let imageURL: URL?
    private let platformName: String
    private let platformCode: String?
    private let title: String
    private let price: PriceTagContent?
    private let priceUnavailableText: String?

    public init(
        imageURL: URL?, platformName: String, platformCode: String?, title: String, price: PriceTagContent?,
        priceUnavailableText: String? = nil
    ) {
        self.imageURL = imageURL
        self.platformName = platformName
        self.platformCode = platformCode
        self.title = title
        self.price = price
        self.priceUnavailableText = priceUnavailableText
    }

    public var body: some View {
        ImageLeadingLayout(spacing: CouliSpacing.s3) {
            ProductImageFrame(side: CouliComponentMetric.listImage) { ProductImage(url: imageURL) }
            VStack(alignment: .leading, spacing: CouliSpacing.s1) {
                BadgedTitle(
                    platform: platformName, platformCode: platformCode, title: title, style: .footnote, lineLimit: 2
                )
                if let priceUnavailableText {
                    Text(verbatim: priceUnavailableText)
                        .couliFont(.caption)
                        .foregroundColor(CouliColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let price {
                    CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                        PriceTag(price, size: .compact)
                        PriceSubLine(price)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(CouliSpacing.s3)
        .background(CouliColor.backgroundSurface)
        .accessibilityElement(children: .combine)
    }
}

/// 文案段勾选（ShareCopyEditor 的勾选项）：系统 Toggle 的样式，以系统勾号和品牌浅底表示选中，
/// 整行可点（命中区 ≥ 44）；禁用时（固定段、编辑中）图形与文字变灰，读屏照系统开关读状态。
public struct ShareCheckToggleStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        ShareCheckRow(configuration: configuration)
    }

    private struct ShareCheckRow: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                HStack(spacing: CouliSpacing.s1) {
                    Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                        .couliFont(.body)
                        .foregroundColor(isEnabled ? CouliColor.brandEmphasis : CouliColor.textSecondary)
                        .accessibilityHidden(true)
                    configuration.label
                        .couliFont(.footnote)
                        .foregroundColor(isEnabled ? CouliColor.textPrimary : CouliColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, CouliSpacing.s2)
                .padding(.horizontal, CouliSpacing.s2)
                .background(configuration.isOn && isEnabled ? CouliColor.brandSubtle : CouliColor.backgroundMuted,
                            in: Capsule())
                .frame(minHeight: CouliHitTarget.minimum)
                .contentShape(Rectangle())
            }
            .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
            .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
        }
    }
}

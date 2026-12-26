import SwiftUI
import UIKit

// 商品详情页主体（APP-06v-a，App 内高保真第 1 批定稿 Product-v2 / ProductJd / ProductOffShelf-v3 /
// ProductPriceCompareCancelled-v2）：头图、价格大卡、口径块。旧的 ProductHeroImage / ProductDetailHeader / DisclaimerFooter(.boxed)
// 保持不变（DS 目录基准不动），详情页改用这里的新件。测量编号（product.*）只在有测量接收方时上报（Release 没有接收方）。

// MARK: - 头图

/// 详情头图（GUIDE §6「详情头图完整显示 contain」，画板 358 × 264、圆角 8、1 描边）：占位底 + 商品图完整显示，
/// 两侧 / 上下露出占位底；加载中、为空、失败只显示占位底。单图（契约 image，G-D03）。
/// - `adLabel`：BR-TEXT-17 推广标识原文（非 null 才给），左上 8 白底描边角标（G-D04），读屏读在图名之前、只读一次。
/// - `grayscale`：下架原位置灰（ProductOffShelf-v3）：整块头图去色（商品图、占位底、描边一起饱和度 0；不是加蒙层）。
public struct ProductDetailHero: View {
    /// 画板 Product-v2 头图框 358 × 264（含描边）。
    public static let aspectRatio: CGFloat = 358.0 / 264.0

    private let url: URL?
    private let accessibilityLabel: String
    private let adLabel: String?
    private let grayscale: Bool
    @State private var phase: ProductImagePhase = .none
    private let onPhase: (ProductImagePhase) -> Void

    public init(url: URL?, accessibilityLabel: String, adLabel: String? = nil, grayscale: Bool = false,
                onPhase: @escaping (ProductImagePhase) -> Void = { _ in }) {
        self.onPhase = onPhase
        self.url = url
        self.accessibilityLabel = accessibilityLabel
        self.adLabel = adLabel
        self.grayscale = grayscale
    }

    /// 读屏名：有角标时角标原文在前（「广告 · 平台原文，商品图片，{标题}」）。
    static func spoken(_ label: String, adLabel: String?) -> String {
        adLabel.map { $0 + PriceTerms.spokenPause + label } ?? label
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: CouliRadius.small, style: .continuous)
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            CouliColor.backgroundPlaceholder
            ProductRemoteImage(url: url, contentMode: .fit) { phase = $0 }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let adLabel {
                CouliTag(adLabel, style: .outline)
                    .fixedSize()
                    .couliProbe("product.adLabel", role: "ad-label", text: adLabel)
                    .padding(CouliSpacing.s2)
            }
        }
        .aspectRatio(Self.aspectRatio, contentMode: .fit)
        .clipShape(shape)
        .overlay(shape.strokeBorder(CouliColor.borderSubtle, lineWidth: CouliComponentMetric.controlBorderWidth))
        // 下架：整块头图去色（商品图饱和度 0；深色占位底本身带一点暖色，也一并去色，整块读作「灰掉」）
        .modifier(ProductGrayscale(enabled: grayscale))
        .couliProbe("product.hero", role: "hero")
        // 读屏只有一项图片「（角标原文，）商品图片，{标题}」。用 accessibilityRepresentation 而不是
        // accessibilityElement(children: .ignore)：后者在 XCUI 无障碍树里仍把角标文字挂成子节点（同 PlatformBadge）。
        .accessibilityRepresentation {
            Image(uiImage: UIImage())
                .accessibilityLabel(Text(verbatim: Self.spoken(accessibilityLabel, adLabel: adLabel)))
        }
        // UI 测试据此核对加载结果（成功显示图片、失败与为空显示占位）。
        .accessibilityIdentifier("product.image.\(phase.rawValue)")
        .onChange(of: phase, perform: onPhase)
    }
}

/// 去色（饱和度 0，不是加蒙层）；关闭时不加任何修饰。
struct ProductGrayscale: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.saturation(0)
        } else {
            content
        }
    }
}

// MARK: - 金额段

// MARK: - 价格大卡

/// 商品详情主卡。券明细与价格说明由业务层提供，常规报价不在正文重复券前价、预估返后与取价时间。
/// - `rebateOverride`：比价无返利原因行（ProductPriceCompareCancelled-v2）放在返利标签的位置、替代返利标签。
/// - `offShelfLabel`：下架原位置灰（ProductOffShelf-v3）：卡顶灰胶囊、标题与店铺次要色，价格 / 返利 / 预估返后 / 取价 /
///   优惠标签 / 分隔线全部不显示；读屏卡片读「商品已下架，{平台}，{标题}」。
/// - `width`：卡片外框宽，由页面按视口宽算出（不受内容撑宽）；给了才对超长金额做退档判断。
/// 判定全部来自 `ProductCardData`（映射不变），这里只排版。
public struct ProductDetailCard: View {
    private let data: ProductCardData
    private let fetchedAt: String?
    private let shopName: String?
    private let salesText: String?
    private let staleNote: String?
    private let offShelfLabel: String?
    private let rebateOverride: AnyView?
    private let coupon: AnyView?
    private let info: AnyView?
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var showInfo = false
    @AccessibilityFocusState private var infoFocused: Bool
    private let width: CGFloat?

    public init(
        _ data: ProductCardData,
        fetchedAt: String? = nil,
        shopName: String? = nil,
        salesText: String? = nil,
        staleNote: String? = nil,
        offShelfLabel: String? = nil,
        rebateOverride: AnyView? = nil,
        coupon: AnyView? = nil,
        info: AnyView? = nil,
        width: CGFloat? = nil
    ) {
        self.width = width
        self.data = data
        self.fetchedAt = fetchedAt
        self.shopName = shopName
        self.salesText = salesText
        self.staleNote = staleNote
        self.offShelfLabel = offShelfLabel
        self.rebateOverride = rebateOverride
        self.coupon = coupon
        self.info = info
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            if let offShelfLabel {
                offShelf(offShelfLabel)
            } else {
                if !data.hidesPrice {
                    priceBlock
                }
                rebateBlock
                otherTags
                Rectangle()
                    .fill(CouliColor.borderSubtle)
                    .frame(height: CouliComponentMetric.controlBorderWidth)
                    .accessibilityHidden(true)
                titleBlock(color: CouliColor.textPrimary)
            }
        }
        // 金额可用宽 = 卡片外框宽（调用方从页面视口 / 内容列算出，不随内容撑宽）− 左右内边距
        .environment(\.productAmountWidth, width.map { $0 - CouliSpacing.s4 * 2 })
        .couliCard()
        .couliProbe("product.card", role: "card")
    }

    // MARK: 价格

    private var priceBlock: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            mainPrice
            coupon
            specifics
        }
    }

    private var priceLabel: some View {
        Text(verbatim: data.price.mainLabel)
            .couliFont(.footnote)
            .foregroundColor(CouliColor.textSecondary)
            .fixedSize()
    }

    private var priceAmount: some View {
        ProductDetailAmount(text: data.price.mainAmount, style: .display, weight: .couliBold,
                            probeID: "product.amount.price")
            .foregroundColor(CouliColor.priceText)
    }

    /// 口径词与主价按基线对齐；放不下时口径词在上、主价在下（不缩字号、不截断）。用同一组子视图的布局切换，
    /// 不换视图身份（测量与读屏不因切换重建）。
    private var mainPrice: some View {
        ProductPriceRowLayout(spacing: CouliSpacing.s1) {
            if !data.price.mainLabel.isEmpty {
                priceLabel
            }
            priceAmount
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: data.price.mainAccessibilityText))
    }

    @ViewBuilder private var specifics: some View {
        if let label = data.price.presaleLabel {
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
                CouliTag(label, style: .outline)
                note(PriceTerms.presalePriceNote)
            }
        }
        ForEach(data.notes, id: \.self) { value in
            note(value)
        }
    }

    private func note(_ value: String) -> some View {
        Text(verbatim: value)
            .couliFont(.footnote)
            .foregroundColor(CouliColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var rebateBlock: some View {
        if let unavailable = data.priceUnavailableText {
            // 价格不可用（BR-PRICE-01；APP-06a 共性 1）：不显示任何金额与取价时间，只显示这句（比价原因行仍可替代返利位置）。
            Text(verbatim: unavailable)
                .couliFont(.body, weight: .couliSemibold)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let rebateOverride {
                rebateOverride
            }
        } else {
            VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                if let rebateOverride {
                    rebateOverride
                } else if data.showsRebate {
                    rebateRow
                }
                if let staleNote {
                    let stamp = fetchedAt.map { PriceTerms.priceFetchedAt + " " + $0 + PriceTerms.separator } ?? ""
                    note(stamp + staleNote)
                        .accessibilityIdentifier("product.fetchedAt")
                        .couliProbe("product.fetchedAt", role: "text", text: stamp + staleNote)
                }
            }
        }
    }

    /// 返利大标签 + 区间时「以结算为准」：读屏一项、读完整句（「预估返 1.23 元到 2.34 元，以结算为准」）。
    @ViewBuilder private var rebateRow: some View {
        let rebate = data.rebate.hidingAmount(data.amountHidden)
        let note = (data.rebate.kind == .range && !data.amountHidden) ? data.settlementNote : nil
        let spoken = rebate.accessibilityText + (note.map { PriceTerms.spokenPause + $0 } ?? "")
        let row = CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
            ProductDetailRebateTag(content: rebate, hasInfo: info != nil && textSize.isAccessibilitySize)
            if info != nil, !textSize.isAccessibilitySize {
                CouliIconView(.info, size: CouliComponentMetric.iconInline, relativeTo: .footnote)
                    .foregroundColor(CouliColor.textSecondary)
            }
            if let note {
                Text(verbatim: note)
                    .couliFont(.caption)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        if let info {
            Button {
                showInfo = true
            } label: {
                row.frame(minHeight: CouliHitTarget.minimum).contentShape(Rectangle())
            }
            .buttonStyle(CouliPlainButtonStyle())
            .accessibilityLabel(Text(verbatim: spoken + PriceTerms.spokenPause + data.disclaimerButtonLabel))
            .accessibilityIdentifier("product.info")
            .couliProbe("product.info", role: "hit")
            .accessibilityFocused($infoFocused)
            .sheet(isPresented: $showInfo, onDismiss: { infoFocused = true }, content: { info })
        } else {
            row
        }
    }

    @ViewBuilder private var otherTags: some View {
        let tags = data.tags.filter { $0.text != PriceTerms.hasCoupon && $0.text != PriceTerms.noCoupon }
        if !tags.isEmpty {
            TagRow(tags: tags).couliProbe("product.benefitTags", role: "tags")
        }
    }

    private func badgedTitle(color: Color) -> some View {
        BadgedTitle(
            platform: data.platformName,
            platformCode: data.titleCode,
            title: data.title,
            style: .body,
            weight: .couliSemibold,
            lineLimit: nil,
            solidBadge: true,
            isHeader: true,
            color: color
        )
        .couliProbe("product.title", role: "title")
    }

    private func titleBlock(color: Color) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            badgedTitle(color: color)
                .accessibilityIdentifier("product.title")
            if let salesText {
                Text(verbatim: salesText)
                    .couliFont(.caption)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("product.sales")
            }
            shop
        }
    }

    @ViewBuilder private var shop: some View {
        if let shopName {
            Text(verbatim: shopName)
                .couliFont(.caption)
                .foregroundColor(CouliColor.textSecondary)
        }
    }

    /// 下架：卡顶灰胶囊 → 来源 + 标题（次要色）→ 店铺；胶囊与标题读屏合为一项「商品已下架，淘宝，标题」。
    private func offShelf(_ label: String) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            VStack(alignment: .leading, spacing: CouliSpacing.s3) {
                ProductStatusCapsule(label)
                    .couliProbe("product.offShelf", role: "capsule")
                badgedTitle(color: CouliColor.textSecondary)
            }
            // 读屏一项「商品已下架，{平台}，{标题}」。用 accessibilityRepresentation：children: .ignore 在 XCUI 树里仍把胶囊文字
            // 挂成子节点，「商品已下架」会被数两次（APP-06v-b G-D07 只许卡上一处，同头图 K8 做法）。
            .accessibilityRepresentation {
                Text(verbatim: label + PriceTerms.spokenPause
                    + BadgedTitle.accessibilityText(platform: data.platformName, title: data.title))
                    .accessibilityAddTraits(.isHeader)
            }
            .accessibilityIdentifier("product.title")
            shop
                .padding(.top, -CouliSpacing.s2)
        }
    }
}

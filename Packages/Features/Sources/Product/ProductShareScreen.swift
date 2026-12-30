import Combine
import DesignSystem
import ProductSearch
import SwiftUI
import Trade

/// 分享页用到的文案键（三端同名）。契约已有的（share.*、price_basis*、platform.tag.*）直接取；其余在 App 草稿表 ShareDraftTexts
/// （TODO(N-27) 待定稿，不得提审）。本模块不出现中文。
public enum ProductShareKeys {
    public static let title = "share.title"
    public static let generating = "share.generating"
    public static let cancel = "share.cancel"
    public static let gotIt = "share.ok"
    public static let confirm = "share.confirm"
    public static let retry = "share.retry"
    public static let generateFailed = "share.generate_failed"
    public static let authRequired = "share.auth_required"
    public static let goAuthorize = "share.go_auth"
    public static let estPromo = "share.est_promo"
    public static let estPromoNote = "share.est_promo.note"
    public static let imagesTitle = "share.images.title"
    public static let imagesSelected = "share.images.selected"
    public static let selectAll = "share.images.select_all"
    public static let deselectAll = "share.images.deselect_all"
    public static let imagesNote = "share.images.note"
    public static let poster = "share.images.poster"
    public static let imageLabel = "share.image.a11y"
    public static let imageSelect = "share.image.select"
    public static let imageSelected = "share.image.selected"
    public static let imageFailed = "share.image.failed"
    public static let copyTitle = "share.copy.title"
    public static let edit = "share.copy.edit"
    public static let edited = "share.copy.edited"
    public static let editing = "share.copy.editing"
    public static let done = "share.copy.done"
    public static let includeTitle = "share.copy.include_title"
    public static let editedNote = "share.copy.edited_note"
    public static let lockedNote = "share.copy.locked_note"
    public static let editingTicksNote = "share.copy.editing_ticks_note"
    public static let copyNote = "share.copy.note"
    public static let editingBarNote = "share.editing_bar_note"
    public static let required = "share.include.required"
    public static let tpwdCaption = "share.tpwd.caption"
    public static let linkCaption = "share.link.caption"
    public static let copyTpwdOnly = "share.copy_tpwd_only"
    public static let copyLinkOnly = "share.copy_link_only"
    public static let copyText = "share.copy_text"
    public static let copied = "share.copied"
    public static let systemShare = "share.system_share"
    public static let overwriteConfirm = "share.copy_text.regen_confirm"
    public static let recipient = "hub.preview"
    public static let moveUp = "hub.preview.up"
    public static let moveDown = "hub.preview.down"
    public static let previewClose = "share.preview.close"
    public static let previewPosition = "share.preview.position"
    /// 30101 / 30111 以外、只给【知道了】的明确拒绝：重试也只会得到同样的结论（下架、失效、不支持、停用、未成年、不可转链）。
    static let finalRefusals: Set<Int> = [30121, 30131, 30141, 30143, 30148, 30153, 30413]
    /// 勾选名（契约 share.include.*）。有券时价格段叫「券后价」，无券叫「售价」（BR-PRICE-17）。
    static func include(_ part: ShareCopyPart, hasCoupon: Bool) -> String {
        switch part {
        case .title: "share.include.title"
        case .priceLine: hasCoupon ? "share.include.price" : "share.include.sale_price"
        case .preCouponLine: "share.include.pre_coupon"
        case .couponLine: "share.include.coupon"
        case .tpwdLine: "share.include.tpwd"
        case .linkLine: "share.include.link"
        }
    }
}

/// 分享页配置（App 组合：执行器、文案、商品摘要、出口）。
@MainActor
public final class ProductSharePageConfig: ObservableObject {
    public let controller: ShareController
    public let texts: SearchTexts
    /// 详情交来的商品卡（摘要用）；nil 时摘要只写平台与文案标题段。
    public let product: [String: Any]?
    /// 页顶轻提示（写入、手动打开和保存结果）。
    @Published public var toast: CouliToastMessage?
    /// 权限被系统拒绝且已有设置引导时，不再叠一条通用保存失败。
    public var showingPhotoGuide: () -> Bool = { false }
    /// 【知道了】【取消】：离开本页（回到详情）。
    public var onBack: () -> Void = {}
    /// 30101 / 30111【去授权】：打开授权（App 接授权管理页）；回来后本页【重试】是新请求。
    public var onAuthorize: (_ code: Int) -> Void = { _ in }
    /// 未接入 SDK 时不探测安装状态，不提供打开入口。
    public var wechatStatus: () -> ShareWechatStatus = { .disabled }
    public var onOpenWechat: () -> Bool = { false }
    public var copyContextCurrent: () -> Bool = { true }
    @Published public internal(set) var copyReceipt: ShareCopyReceipt?
    var copyBusy = false
    var copyRevision = UUID()
    var copyWarningID: UUID?
    var openingWechatID: UUID?
    var copyLifetime: AnyCancellable?
    /// 写剪贴板（App 的唯一写入口），写成返回 true。
    public var onCopy: (_ text: String) -> Bool = { _ in false }

    public init(controller: ShareController, texts: SearchTexts, product: [String: Any]?) {
        self.controller = controller
        self.texts = texts
        self.product = product
        observeCopyLifetime()
    }
}

/// 分享商品页（ProductShare-v2 / Jd / Edit / Edited / EditOverwriteConfirm / NoImage；APP-13s）：系统导航栏（标题 + 系统返回，可侧滑）→
/// 可滚内容（预估推广收益提示 → 商品摘要 → 商品图网格 → 分享文案 → 口令 / 链接卡）→ 固定底栏（只复制口令 / 链接、复制文案、主按钮【分享】）。
/// 生成中按本端整页加载（转圈 + 说明 +【取消】）；生成失败用系统弹窗【知道了】【重试】（ProductShareUnavailable-v2 的按钮）。
/// 微信只支持从复制确认页手动打开，未配置时不显示入口。
public struct ProductShareScreen<PreviewModifier: ViewModifier>: View {
    private let previewModifier: PreviewModifier
    private let config: ProductSharePageConfig
    @ObservedObject private var controller: ShareController
    @State private var failure: ShareController.ShareFailure?

    public init(config: ProductSharePageConfig, previewModifier: PreviewModifier) {
        self.previewModifier = previewModifier
        self.config = config
        controller = config.controller
    }

    private var texts: SearchTexts {
        config.texts
    }

    public var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CouliColor.backgroundCanvas.ignoresSafeArea())
            .couliInlineTitle(texts.text(ProductShareKeys.title))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("share.page")
            .task { controller.start() }
            .onChange(of: controller.phase) { phase in
                if case let .failed(reason) = phase {
                    failure = reason
                }
            }
            .alert(
                Text(verbatim: failure.map { message($0) } ?? ""),
                isPresented: Binding(get: { failure != nil }, set: { _ in }),
                presenting: failure
            ) { reason in
                failureActions(reason)
            }
            .alert(
                Text(verbatim: texts.text(ProductShareKeys.overwriteConfirm)),
                isPresented: Binding(get: { controller.pendingOverwrite != nil }, set: { _ in })
            ) {
                Button(role: .cancel) {
                    controller.cancelOverwrite()
                } label: {
                    Text(verbatim: texts.text(ProductShareKeys.cancel))
                }
                Button {
                    controller.confirmOverwrite()
                } label: {
                    Text(verbatim: texts.text(ProductShareKeys.confirm))
                }
            }
            .fullScreenCover(isPresented: Binding(
                get: { controller.previewIndex != nil },
                set: { shown in
                    if !shown {
                        controller.closePreview()
                    }
                }
            )) {
                ProductSharePreview(config: config, controller: controller)
                    .modifier(previewModifier)
            }
            .background(
                SystemShareSheetHost(request: controller.handoff, isCurrent: { [weak controller] id in
                    controller?.handoff?.id == id && controller?.sessionCurrent == true
                }, onFinish: { [controller] id, outcome in
                    controller.finishHandoff(id, outcome: outcome)
                })
            )
            .modifier(ShareCopyPresentation(config: config))
    }

    @ViewBuilder private var content: some View {
        switch controller.phase {
        case .generating:
            generatingView
        case let .failed(reason):
            failedView(reason)
        case .ready:
            if let materials = controller.materials {
                ProductShareContent(
                    config: config,
                    controller: controller,
                    materials: materials,
                    album: controller.album
                )
            }
        }
    }

    /// 生成中（本端整页加载，ProductShareConverting-v2 的转圈 + 说明 +【取消】）。
    private var generatingView: some View {
        VStack(spacing: CouliSpacing.s4) {
            ProgressView()
                .accessibilityHidden(true)
            Text(verbatim: texts.text(ProductShareKeys.generating))
                .couliFont(.body, weight: .couliSemibold)
                .foregroundColor(CouliColor.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            CouliButton(texts.text(ProductShareKeys.cancel), kind: .text) {
                controller.cancelGeneration()
                config.onBack()
            }
            .accessibilityIdentifier("share.generating.cancel")
        }
        .padding(CouliSpacing.s6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("share.generating")
    }

    /// 失败后的页面底（弹窗关掉之后仍可重试；授权类另给【去授权】）。
    @ViewBuilder private func failedView(_ reason: ShareController.ShareFailure) -> some View {
        switch reason {
        case let .authRequired(code):
            EmptyState(
                icon: .alert, title: message(reason), actionTitle: texts.text(ProductShareKeys.goAuthorize),
                actionKind: .primary
            ) {
                config.onAuthorize(code)
            }
            .overlay(alignment: .bottom) {
                CouliButton(texts.text(ProductShareKeys.retry), kind: .text) { controller.retry() }
                    .accessibilityIdentifier("share.retry")
                    .padding(.bottom, CouliSpacing.s6)
            }
            .accessibilityIdentifier("share.error")
        case let .refused(code, _) where ProductShareKeys.finalRefusals.contains(code):
            EmptyState(icon: .alert, title: message(reason))
                .accessibilityIdentifier("share.error")
        default:
            ErrorState(title: message(reason), retryTitle: texts.text(ProductShareKeys.retry)) {
                controller.retry()
            }
            .accessibilityIdentifier("share.error")
        }
    }

    @ViewBuilder private func failureActions(_ reason: ShareController.ShareFailure) -> some View {
        Button(role: .cancel) {
            failure = nil
            config.onBack()
        } label: {
            Text(verbatim: texts.text(ProductShareKeys.gotIt))
        }
        switch reason {
        case let .authRequired(code):
            Button {
                failure = nil
                config.onAuthorize(code)
            } label: {
                Text(verbatim: texts.text(ProductShareKeys.goAuthorize))
            }
        case let .refused(code, _) where ProductShareKeys.finalRefusals.contains(code):
            EmptyView()
        default:
            Button {
                failure = nil
                controller.retry()
            } label: {
                Text(verbatim: texts.text(ProductShareKeys.retry))
            }
        }
    }

    /// 失败文案：明确拒绝用契约错误文案（error.<code>）；授权类用分享自己的说法；其余（含结果未明）用「分享链接生成失败，请稍后重试」。
    private func message(_ reason: ShareController.ShareFailure) -> String {
        let platformName = texts.text("platform.tag." + controller.request.platform)
        switch reason {
        case .authRequired:
            return texts.format(ProductShareKeys.authRequired, ["platform_name": platformName])
        case let .refused(code, _):
            let text = texts.text(code == 30148 ? "no_rebate.notice" : "error.\(code)")
            return text.isEmpty ? texts.text(ProductShareKeys.generateFailed) : text
        case let .unavailable(code, reason):
            if code == 50301, let reason, reason == "not_launched" || reason == "maintenance" {
                return texts.format("error.50301.\(reason)", ["platform_name": platformName])
            }
            if code == 42901 || code == 10005 {
                return texts.text("error.\(code ?? 0)")
            }
            return texts.text(ProductShareKeys.generateFailed)
        }
    }
}

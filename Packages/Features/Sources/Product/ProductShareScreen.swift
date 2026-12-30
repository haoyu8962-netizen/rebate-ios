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
    public static let backToProduct = "btn.back_to_product"
    public static let contact = "trade.contact"
    public static let copiedForShare = "share.system_share.copied"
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
    public static let editor = "share.copy.editor"
    public static let resume = "share.copy.resume"
    public static let resumeAction = "share.copy.resume_action"
    public static let draft = "share.copy.draft"
    public static let discard = "share.copy.discard"
    public static let leave = "share.copy.leave"
    public static let leaveDetail = "share.copy.leave_detail"
    public static let stay = "share.copy.stay"
    public static let discardExit = "share.copy.discard_exit"
    public static let session = "hub.session"
    public static let done = "share.copy.done"
    public static let includeTitle = "share.copy.include_title"
    public static let editedNote = "share.copy.edited_note"
    public static let lockedNote = "share.copy.locked_note"
    public static let copyNote = "share.copy.note"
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
    /// 页顶轻提示（已复制）。
    @Published public var toast: CouliToastMessage?
    /// 【知道了】【取消】：离开本页（回到详情）。
    public var onBack: () -> Void = {}
    /// 只有用户主动点击才打开授权管理。回到本页时由 App 验证是否完成同一次授权。
    public var onAuthorize: (_ code: Int) -> Void = { _ in }
    public var onReturn: () -> Void = {}
    public var onContact: () -> Void = {}
    public var canPresent: () -> Bool = { true }
    /// 写剪贴板（App 的唯一写入口）；写成返回 true。
    public var onCopy: (_ text: String) -> Bool = { _ in false }

    public init(controller: ShareController, texts: SearchTexts, product: [String: Any]?) {
        self.controller = controller
        self.texts = texts
        self.product = product
    }

    /// 复制一段文字：写成功给「已复制」轻提示（复制是本机结果，不代表已发给好友）。
    func copy(_ text: String) {
        guard controller.checkEditorOwner(), controller.canAct, controller.handoff == nil, !text.isEmpty,
              canPresent(), onCopy(text), controller.checkEditorOwner(), canPresent() else { return }
        toast = CouliToastMessage(texts.text(ProductShareKeys.copied))
    }

    /// D-06：只有点【分享】才复制已确认文案。写板只走本机统一入口，取消系统面板不重做。
    func share() {
        guard controller.checkEditorOwner(), canPresent(), controller.handoff == nil,
              let recipient = controller.recipient, !recipient.text.isEmpty else { return }
        let copied = onCopy(recipient.text)
        guard controller.checkEditorOwner(), canPresent(), controller.recipient == recipient else { return }
        if copied {
            toast = CouliToastMessage(texts.text(ProductShareKeys.copiedForShare))
        }
        guard canPresent(), controller.recipient == recipient else { return }
        controller.startHandoff()
    }
}

/// 分享商品页。已生成时显示商品、推广收益、文案、素材与预览。草稿保留在当前页面，离开前确认。
/// 生成中按本端整页加载，失败在本页给对应的恢复操作。
/// 本切片不画：微信好友 / 朋友圈（未接微信 SDK，按本机没有微信处理）、保存图片 / 保存到手机（相册权限另单）、查看分享订单。
public struct ProductShareScreen: View {
    private let config: ProductSharePageConfig
    @ObservedObject private var controller: ShareController
    @State private var authorizationCode: Int?
    @State private var approvedCode: Int?

    public init(config: ProductSharePageConfig) {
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
            .navigationTitle(Text(verbatim: texts.text(ProductShareKeys.title)))
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("share.page")
            .task { controller.start() }
            .onChange(of: controller.phase) { _ in
                authorizationCode = nil
                approvedCode = nil
            }
            .sheet(isPresented: Binding(
                get: { authorizationCode != nil },
                set: {
                    if !$0 {
                        authorizationCode = nil
                    }
                }
            ), onDismiss: continueAuthorization) {
                if let code = authorizationCode {
                    ShareAuthorizationExplanation(code: code, platform: controller.request.platform, texts: texts) {
                        approvedCode = code
                        authorizationCode = nil
                    }
                }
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
            }
            .background(
                SystemShareSheetHost(request: controller.handoff, canPresent: { [weak config] id in
                    guard let config, config.canPresent(), config.controller.handoff?.id == id else { return false }
                    return config.controller.checkEditorOwner()
                }, onFinish: { [controller] id, outcome in
                    controller.finishHandoff(id, outcome: outcome)
                })
            )
    }

    private func continueAuthorization() {
        guard let code = approvedCode else { return }
        approvedCode = nil
        guard controller.acceptsAuthorization(code), config.canPresent() else { return }
        config.onAuthorize(code)
    }

    @ViewBuilder private var content: some View {
        switch controller.phase {
        case .generating:
            generatingView
        case .sessionChanged:
            EmptyState(icon: .alert, title: texts.text(ProductShareKeys.session),
                       actionTitle: texts.text(ProductShareKeys.gotIt), actionKind: .primary) {
                config.onBack()
            }
            .accessibilityIdentifier("share.sessionChanged")
        case let .failed(reason):
            failedView(reason)
        case .ready:
            if let materials = controller.materials {
                ProductShareContent(config: config, controller: controller, materials: materials)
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
            CouliButton(texts.text(ProductShareKeys.cancel), kind: .text) { config.onBack() }
                .accessibilityIdentifier("share.generating.cancel")
        }
        .padding(CouliSpacing.s6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("share.generating")
    }

    @ViewBuilder private func failedView(_ reason: ShareController.ShareFailure) -> some View {
        if reason.canRetry {
            ErrorState(title: message(reason), retryTitle: texts.text(ProductShareKeys.retry)) {
                controller.retry()
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("share.error")
        } else {
            ScrollView {
                VStack(spacing: CouliSpacing.s3) {
                    EmptyState(icon: .alert, title: message(reason))
                    switch reason {
                    case let .authRequired(code):
                        CouliButton(texts.text(ProductShareKeys.goAuthorize), fillsWidth: true) {
                            guard controller.acceptsAuthorization(code) else { return }
                            authorizationCode = code
                        }
                        .accessibilityIdentifier("share.authorize")
                        backButton
                    case .refused(30153, _):
                        CouliButton(texts.text(ProductShareKeys.contact), fillsWidth: true, action: config.onContact)
                            .accessibilityIdentifier("share.contact")
                        backButton
                    default:
                        CouliButton(texts.text(ProductShareKeys.gotIt)) { config.onBack() }
                            .accessibilityIdentifier("share.acknowledge")
                    }
                }
                .padding(CouliSpacing.s4)
                .frame(maxWidth: ProductLayout.maxContentWidth)
                .frame(maxWidth: .infinity)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("share.error")
        }
    }

    private var backButton: some View {
        CouliButton(texts.text(ProductShareKeys.backToProduct), kind: .text) { config.onBack() }
            .accessibilityIdentifier("share.backToProduct")
    }

    private func message(_ reason: ShareController.ShareFailure) -> String {
        let platformName = texts.text("platform.tag." + controller.request.platform)
        switch reason {
        case let .authRequired(code):
            return texts.text("error.\(code)")
        case let .refused(code, reason):
            let unavailable = (code == 30101 || code == 30102) && reason == "auth_unavailable"
            let text = texts.text("error.\(code)" + (unavailable ? ".auth_unavailable" : ""))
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

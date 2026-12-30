import DesignSystem
import ProductSearch
import SwiftUI
import Trade

/// 大屏（最小宽度 ≥ 600pt，03 §10.4）：弹窗与半屏内容限宽并水平居中，遮罩仍盖满窗口。
enum PurchaseLayout {
    static let maxContentWidth: CGFloat = 600
}

/// 购买浮层（APP-06b）：盖在发起页（详情、搜索）之上，按执行器状态渲染——
/// 加载层 ProductBuyOpening、浏览器提示 ProductJumpBrowser、确认框 ProductPriceChanged(+RebateGone) / ProductRebateGone / 券失效、
/// 比价无返利居中弹窗 ProductPriceCompareNoRebate-v2（APP-06v G-D10）、授权半屏 ProductAuthSheet、
/// 授权后续选择 ProductAuthDeclined /
/// ProductAuthFailed、ProductAuthUnavailable、授权结果查不到、JumpTip、ProductJumpSdkFailed、错误提示（30103 /
/// 30121 / 30151 / 30153 / 50303）与轻提示。
/// 半屏用系统呈现和下滑关闭。居中弹窗遮罩不关闭，系统返回由发起页转成「取消 / 关闭」。
public struct PurchaseOverlay: ViewModifier {
    @ObservedObject var controller: OpenPurchaseController
    let text: PurchaseText
    let host: PurchaseOverlayHost
    private let showsTimeoutBanner: Bool
    @State private var toast: CouliToastMessage?
    @State private var sheetVisible = false
    @Environment(\.dynamicTypeSize) var dynamicTypeSize

    /// `host` 缺省 `.search`（不画常驻说明行的一侧，显示完整的安装说明合并句，宁可多说不可少说）；App 组装处都显式传。
    public init(controller: OpenPurchaseController, texts: SearchTexts, host: PurchaseOverlayHost = .search,
                showsTimeoutBanner: Bool = false) {
        self.controller = controller
        self.showsTimeoutBanner = showsTimeoutBanner
        text = PurchaseText(texts: texts)
        self.host = host
    }

    var state: PurchaseState {
        controller.state
    }

    var platform: String {
        state.platform
    }

    /// 仅没有自己超时条的原生页面使用。网页仍使用原有的重试与取消弹窗。
    @ViewBuilder private func page(_ content: Content) -> some View {
        if showsTimeoutBanner {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                if state.phase == .timeout, !controller.isPageConversion {
                    let ticket = state.loadingTicket
                    RetryBanner(message: text.text(PurchaseKeys.timeout), retryTitle: text.text(PurchaseKeys.retry),
                                isEnabled: !state.rateLimited) {
                        controller.retryAfterTimeout(ticket)
                    }
                    .padding(.horizontal, CouliSpacing.s4)
                    .padding(.vertical, CouliSpacing.s2)
                    .accessibilityIdentifier("purchase.buyTimeout")
                }
            }
        } else {
            content
        }
    }

    public func body(content: Content) -> some View {
        // 渲染时一次取出全部按钮回调（r3g NEW-02）：每个回调只带这次渲染的票据，执行时不读当前状态。
        let actions = overlayActions()
        let alert = confirmation(actions)
        let systemModal = state.dialog?.isSheet == true || alert != nil
        let inlineDialog = state.dialog != nil && !systemModal
        let progress = state.phase == .loading || state.browserNotice
        return page(content)
            // 居中弹窗：遮罩不关闭（要用户明确选择）；读屏双指擦除等同【取消】
            .couliPanel(isPresented: inlineDialog) {
                dialog.frame(maxWidth: PurchaseLayout.maxContentWidth)
                    .accessibilityAction(.escape) { actions.dismiss() }
            }
            .couliPanel(isPresented: state.phase == .loading) {
                ProgressPanel(
                    title: text.text(PurchaseKeys.opening, platform: platform),
                    cancelTitle: text.text(PurchaseKeys.openingCancel),
                    onCancel: actions.cancelLoading
                )
                .accessibilityIdentifier("purchase.opening")
                .accessibilityAction(.escape) { actions.cancelLoading() }
            }
            .couliPanel(isPresented: controller.isPageConversion && state.phase == .timeout) {
                webTimeout
            }
            .couliPanel(isPresented: state.browserNotice) {
                ProgressPanel(
                    title: text.text(PurchaseKeys.browserNotice, platform: platform),
                    cancelTitle: text.text(PurchaseKeys.openingCancel),
                    onCancel: actions.cancelBrowser
                )
                .accessibilityIdentifier("purchase.browser")
                .accessibilityAction(.escape) { actions.cancelBrowser() }
            }
            .couliToast($toast)
            .modifier(PurchaseNavigation(host: host, covered: progress || inlineDialog))
            // 过渡到系统弹窗、半屏时也隔离下方商品。两种呈现本身都在这层之外。
            .allowsHitTesting(!systemModal)
            .accessibilityElement(children: .contain)
            .accessibilityHidden(systemModal)
            // 关闭授权半屏会同步产生下一张票据。等系统退完半屏再弹确认，否则 iOS 27 上可能丢弃提示。
            // 过渡中 systemModal 仍按真实票据隔离下层，不缓存上次的按钮回调。
            .modifier(PurchaseConfirmationAlert(item: sheetVisible ? nil : alert))
            .sheet(item: sheetBinding(actions), onDismiss: { sheetVisible = false }, content: purchaseSheet)
            .onChange(of: state.toast) { value in
                guard let value else { return }
                let key = host.displayKey(value.key)
                toast = CouliToastMessage(
                    text.withTrace(key, platform: platform, traceId: value.traceId),
                    icon: PurchaseToastIcon.icon(for: key)
                )
                controller.consumeToast()
            }
    }

    private func purchaseSheet(_ item: PurchaseSheetItem) -> some View {
        PurchaseSheet(controller: controller, text: text, item: item)
            .frame(maxWidth: PurchaseLayout.maxContentWidth)
            .onAppear { sheetVisible = true }
    }

    /// 系统手势和关闭键回传同一张票据。迟到的关闭回调不能取消下一次操作。
    func sheetBinding(_ actions: PurchaseDialogActions) -> Binding<PurchaseSheetItem?> {
        let item = sheetItem(actions)
        return Binding(get: { item }, set: { value in
            if value == nil {
                item?.actions.dismiss()
            }
        })
    }

    private func sheetItem(_ actions: PurchaseDialogActions) -> PurchaseSheetItem? {
        guard let ticket = state.dialogTicket else { return nil }
        let kind: PurchaseSheetItem.Kind
        switch state.dialog {
        case let .authSheet(platform, _):
            kind = .auth(platform, title: text.withTrace(authTitleKey(platform), platform: platform, traceId: nil))
        case let .jumpTip(platform):
            kind = .tip(platform)
        default:
            return nil
        }
        return PurchaseSheetItem(ticket: ticket, kind: kind, actions: actions)
    }

    private func authTitleKey(_ platform: String) -> String {
        if let code = controller.pendingAuthCode {
            return "error.\(code)"
        }
        return platform == "pdd" ? "error.30111" : "error.30101"
    }
}

/// 购买浮层盖在哪一页（评审 r1 S1-1 / S2-1）：
/// - `.detail`：详情页有底栏上方的常驻说明行（G-D11），淘宝口令复制提示显示「已复制淘口令」；轻提示让出自绘导航栏。
/// - `.search`：搜索页没有常驻说明行，淘宝口令复制提示仍显示原合并句「安装淘宝后下单才有返利，口令已复制」（只换显示文案，
///   提示时机不变）；轻提示位置不变。
public enum PurchaseOverlayHost: Sendable {
    case detail
    case search
    case linkLanding

    /// 这一页实际显示的文案键。
    func displayKey(_ key: String) -> String {
        if self == .linkLanding, key == PurchaseTextKeys.notInstalledCopied {
            return "link_landing.copied"
        }
        if self == .search, key == PurchaseTextKeys.notInstalledTpwdCopied {
            return PurchaseTextKeys.notInstalledCopied
        }
        return key
    }
}

/// 轻提示图标按文案键分类（APP-06v §2.8；提示时机与文案不变）：取消后已更新 / 复核失败 → 信息 i；维护中 → 警告三角；
/// 已复制口令 → 复制；其余（错误、跳转失败等）不画图标。
enum PurchaseToastIcon {
    static func icon(for key: String) -> CouliToastIcon {
        if key.hasPrefix("trade.cancelled.") || key == PurchaseTextKeys.requote {
            return .info
        }
        if key.hasPrefix("error.50301") {
            return .warning
        }
        if key == PurchaseTextKeys.copied || key == PurchaseTextKeys.notInstalledCopied
            || key == PurchaseTextKeys.notInstalledTpwdCopied {
            return .copy
        }
        return .none
    }
}

public extension View {
    /// 盖上购买浮层（详情、搜索各一份执行器）。
    func purchaseOverlay(_ controller: OpenPurchaseController, texts: SearchTexts,
                         host: PurchaseOverlayHost, showsTimeoutBanner: Bool = false) -> some View {
        modifier(PurchaseOverlay(controller: controller, texts: texts, host: host,
                                 showsTimeoutBanner: showsTimeoutBanner))
    }
}

/// 右上关闭（比价无返利确认，ProductPriceCompareNoRebate-v2）：读屏名 + 回调。
struct DialogClose {
    let label: String
    let action: () -> Void
}

/// 居中弹窗卡（标题 → 正文 → 按钮竖排）：与 DS 弹窗同一外观；正文放不下时滚动，标题与按钮固定；读屏焦点进标题。
/// - `iconColor`：标题前图标颜色（缺省：警告三角错误色、其余主文字色；30153 类用警告色、50303 的 i 用次文字色，APP-06v）。
/// - `close`：右上关闭（缺省无）。有关闭时标题在两侧等宽留白间居中，关闭视觉 24、命中 44 向外溢出到弹窗内边距，读屏顺序在标题之后。
struct DialogCard<Content: View, Buttons: View>: View {
    let title: String
    var icon: CouliIcon?
    var iconColor: Color?
    var close: DialogClose?
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons
    @AccessibilityFocusState private var titleFocused: Bool

    init(
        title: String,
        icon: CouliIcon? = nil,
        iconColor: Color? = nil,
        close: DialogClose? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder buttons: () -> Buttons
    ) {
        self.title = title
        self.icon = icon
        self.iconColor = iconColor
        self.close = close
        self.content = content()
        self.buttons = buttons()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s4) {
            if let close {
                closableTitle(close)
            } else {
                titleRow
            }
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: CouliSpacing.s3) { content }
                ScrollView {
                    VStack(alignment: .leading, spacing: CouliSpacing.s3) { content }
                }
            }
            VStack(spacing: CouliSpacing.s3) { buttons }
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(CouliSpacing.s5)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous).fill(CouliColor.backgroundSurface)
                .couliShadow(.floating)
        )
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            titleFocused = true
        }
    }

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s2) {
            if let icon {
                CouliIconView(icon, size: CouliComponentMetric.iconMedium, relativeTo: .body)
                    .foregroundColor(iconColor ??
                        (icon == .alert ? CouliColor.statusErrorText : CouliColor.textPrimary))
                    .accessibilityHidden(true)
            }
            titleText
        }
    }

    private var titleText: some View {
        Text(verbatim: title)
            .couliFont(.body, weight: .couliSemibold)
            .foregroundColor(CouliColor.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($titleFocused)
    }

    /// 标题居中、右上关闭：左右各留关闭的视觉宽，关闭按钮命中 44 向外溢出（不撑高标题行）。
    private func closableTitle(_ close: DialogClose) -> some View {
        titleText
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, CouliComponentMetric.iconMedium + CouliSpacing.s2)
            .overlay(alignment: .topTrailing) {
                Button(action: close.action) {
                    CouliIconView(.close)
                        .foregroundColor(CouliColor.textSecondary)
                        .couliHitTarget()
                }
                .buttonStyle(CouliPlainButtonStyle(cornerRadius: CouliRadius.small))
                .padding(-CouliSpacing.s2)
                .accessibilityLabel(Text(verbatim: close.label))
                .accessibilityIdentifier("purchase.dialog.close")
            }
    }
}

/// 详情和搜索的系统返回只在进度层、浏览器提示和内嵌确认期间暂停。系统半屏和系统警告框自行接管返回。
private struct PurchaseNavigation: ViewModifier {
    let host: PurchaseOverlayHost
    let covered: Bool

    func body(content: Content) -> some View {
        if host == .detail || host == .search {
            content.toolbar(covered ? .hidden : .visible, for: .navigationBar)
        } else {
            content
        }
    }
}

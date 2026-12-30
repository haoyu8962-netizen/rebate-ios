import DesignSystem
import ProductSearch
import SwiftUI
import Trade

/// 进店只复用购买的说明、弹窗和进度组件。所有按钮都持有渲染时的票据，不能操作下一次点击。
public struct ProductShopOverlay: ViewModifier {
    @ObservedObject private var controller: ProductShopController
    private let text: PurchaseText
    @State private var toast: CouliToastMessage?
    @State private var showingAuthorization = false
    @ScaledMetric(relativeTo: .body) private var navTitleLine: CGFloat = (CouliTextStyle.body.baseSize
        * CouliTextStyle.body.lineHeightMultiple).rounded()

    public init(controller: ProductShopController, texts: SearchTexts) {
        self.controller = controller
        text = PurchaseText(texts: texts)
    }

    public func body(content: Content) -> some View {
        let state = controller.state
        let ticket = state.ticket
        let dismiss = { controller.dismiss(ticket) }
        return content
            .sheet(item: authorization(state), onDismiss: { showingAuthorization = false }, content: { item in
                ShopAuthorizationSheet(controller: controller, presentation: item, text: text)
                    .onAppear { showingAuthorization = true }
            })
            .couliPanel(isPresented: !showingAuthorization && (state.dialog == .retry || state.dialog == .contact)) {
                dialog(state)
                    .frame(maxWidth: PurchaseLayout.maxContentWidth)
                    .accessibilityAction(.escape, dismiss)
            }
            .couliPanel(isPresented: !showingAuthorization && state.busy &&
                (state.dialog == nil || state.dialog == .browser)) {
                    let browser = state.dialog == .browser
                    let loading = state.rechecking ? "auth.confirming" : PurchaseKeys.opening
                    ProgressPanel(
                        title: text.text(
                            browser ? PurchaseKeys.browserNotice : loading,
                            platform: state.platform
                        ),
                        cancelTitle: text.text(PurchaseKeys.openingCancel),
                        onCancel: dismiss
                    )
                    .accessibilityIdentifier(browser ? "shop.browser" : "shop.opening")
                    .accessibilityAction(.escape, dismiss)
            }
            .couliToast($toast, topInset: max(CouliHitTarget.minimum, navTitleLine))
            .onChange(of: state.toast) { value in
                guard let value else { return }
                toast = CouliToastMessage(
                    text.withTrace(value.key, platform: state.platform, traceId: value.traceId),
                    icon: PurchaseToastIcon.icon(for: value.key)
                )
                controller.consumeToast()
            }
    }

    private func authorization(_ state: ProductShopState) -> Binding<ShopAuthorization?> {
        let item: ShopAuthorization? = if case let .authorize(code) = state.dialog, let ticket = state.ticket {
            ShopAuthorization(id: ticket, platform: state.platform, code: code)
        } else {
            nil
        }
        return Binding(get: { item }, set: { value in
            if value == nil, let item {
                controller.dismiss(item.id)
            }
        })
    }

    private func dialog(_ state: ProductShopState) -> some View {
        let ticket = state.ticket
        let contact = state.dialog == .contact
        let title = contact ? state.messageKey ?? PurchaseKeys.manageBlocked :
            (state.rechecking ? PurchaseKeys.authCheckTitle : PurchaseKeys.authDeclinedTitle)
        return DialogCard(
            title: text.text(title, platform: state.platform),
            close: DialogClose(label: text.text(PurchaseKeys.close), action: { controller.dismiss(ticket) })
        ) {
            if !contact {
                let bodyKey = state.rechecking ? "trade.shop.auth_check.body" : "trade.shop.auth_declined.body"
                Text(verbatim: text.text(bodyKey, platform: state.platform))
                    .couliFont(.body)
                    .foregroundColor(CouliColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !contact, let key = state.messageKey, key != title {
                Text(verbatim: text.withTrace(key, platform: state.platform, traceId: state.traceId))
                    .couliFont(.body)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } buttons: {
            if contact {
                CouliButton(text.text(PurchaseKeys.contact), fillsWidth: true) {
                    controller.contactService(ticket)
                }
                .accessibilityIdentifier("shop.contact")
            } else {
                CouliButton(
                    text.text(state.rechecking ? PurchaseKeys.authCheckRetry : PurchaseKeys.retry),
                    isEnabled: !state.rateLimited, fillsWidth: true
                ) {
                    controller.retry(ticket)
                }
                .accessibilityIdentifier("shop.retry")
                if state.rechecking {
                    CouliButton(text.text(PurchaseKeys.cancel), kind: .text, fillsWidth: true) {
                        controller.dismiss(ticket)
                    }
                }
            }
        }
    }
}

private struct ShopAuthorization: Identifiable {
    let id: UUID
    let platform: String
    let code: Int
}

private struct ShopAuthorizationSheet: View {
    @ObservedObject var controller: ProductShopController
    let presentation: ShopAuthorization
    let text: PurchaseText
    @AccessibilityFocusState private var titleFocused: Bool
    @Environment(\.dynamicTypeSize) private var size

    private var busy: Bool {
        controller.state.ticket != presentation.id || controller.state.busy
    }

    private var lines: [String] {
        var lines = [
            text.text(PurchaseKeys.authReason, platform: presentation.platform),
            text.text(PurchaseKeys.authPrivacy, platform: presentation.platform),
        ]
        if presentation.platform == "taobao" {
            lines.append(text.text(PurchaseKeys.authRebindNote))
        }
        return lines
    }

    var body: some View {
        let ticket = presentation.id
        return VStack(alignment: .leading, spacing: CouliSpacing.s4) {
            ScrollView {
                VStack(alignment: .leading, spacing: CouliSpacing.s4) {
                    heading
                    BulletList(lines: lines, style: .body)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                controller.authorize(ticket)
            } label: {
                HStack {
                    if busy {
                        ProgressView()
                    }
                    Text(verbatim: text.text(PurchaseKeys.authGo))
                        .couliFont(.body, weight: .couliSemibold)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum)
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy || controller.state.rateLimited)
            .accessibilityIdentifier("shop.auth.go")
        }
        .padding(.horizontal, CouliSpacing.s5)
        .padding(.top, CouliSpacing.s6)
        .padding(.bottom, CouliSpacing.s4)
        .frame(maxWidth: PurchaseLayout.maxContentWidth)
        .presentationDetents(size.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(busy)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shop.authSheet")
        .accessibilityAction(.escape) {
            if !busy {
                controller.dismiss(ticket)
            }
        }
        .onAppear { titleFocused = true }
    }

    private var heading: some View {
        let title = text.withTrace("error.\(presentation.code)", platform: presentation.platform, traceId: nil)
        return HStack(alignment: .top, spacing: CouliSpacing.s3) {
            if PlatformIcon.hasBuiltinImage(presentation.platform) {
                PlatformIcon(platformCode: presentation.platform, size: .sheet)
                    .accessibilityHidden(true)
            }
            Text(verbatim: title)
                .couliFont(.title, weight: .couliBold)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: CouliHitTarget.minimum, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
            Button {
                controller.dismiss(presentation.id)
            } label: {
                Image(systemName: "xmark")
                    .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .disabled(busy)
            .accessibilityLabel(Text(verbatim: text.text(PurchaseKeys.close)))
        }
    }
}

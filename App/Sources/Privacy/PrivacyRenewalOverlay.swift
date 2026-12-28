import DesignSystem
import Generated
import SwiftUI
import UIKit

/// 保护被服务端暂停的页面。打开新版正文时仍保留原导航栈，拒绝后的退栈交给 Router 统一处理。
struct PrivacyRenewalOverlay: ViewModifier {
    @ObservedObject var renewal: PrivacyRenewal

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!renewal.active)
            .accessibilityHidden(renewal.active)
            .background(PrivacyRenewalPresentation(renewal: renewal.active ? renewal : nil))
    }
}

/// 业务请求可能正在系统半屏里等待，根视图的 overlay 会被该半屏遮住。只在当前场景的原窗口上方承载补同意页，
/// 保留底下的原表单和请求归属。窗口随补同意流程退出，不关闭系统面板，也不触碰其他场景。
private struct PrivacyRenewalPresentation: UIViewRepresentable {
    let renewal: PrivacyRenewal?

    func makeUIView(context _: Context) -> Anchor {
        let anchor = Anchor()
        if #available(iOS 17.0, *) {
            anchor.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Anchor, _: UITraitCollection) in
                view.syncAppearance()
            }
        }
        anchor.isUserInteractionEnabled = false
        anchor.isAccessibilityElement = false
        return anchor
    }

    func updateUIView(_ view: Anchor, context _: Context) {
        view.update(renewal)
    }

    static func dismantleUIView(_ view: Anchor, coordinator _: ()) {
        view.update(nil)
    }

    final class Anchor: UIView {
        private weak var requested: PrivacyRenewal?
        private weak var current: PrivacyRenewal?
        private weak var source: UIWindow?
        private var presentation: UIWindow?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            update(requested)
        }

        @available(iOS, deprecated: 17.0, message: "iOS 17 起通过 registerForTraitChanges 观察外观")
        override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
            super.traitCollectionDidChange(previousTraitCollection)
            if #unavailable(iOS 17.0) {
                syncAppearance()
            }
        }

        // 补同意页有独立窗口。只同步它的来源窗口，不重建页面，也不改动阅读和选择状态。
        func syncAppearance() {
            guard let source, source === window, let presentation,
                  presentation.windowScene === source.windowScene,
                  presentation.overrideUserInterfaceStyle != source.overrideUserInterfaceStyle else { return }
            presentation.overrideUserInterfaceStyle = source.overrideUserInterfaceStyle
        }

        func update(_ renewal: PrivacyRenewal?) {
            requested = renewal
            guard let renewal, renewal.active, let window, let scene = window.windowScene else {
                close()
                return
            }
            if current === renewal, source === window, presentation?.windowScene === scene {
                syncAppearance()
                return
            }
            close()
            let host = UIHostingController(rootView: PrivacyRenewalPage(renewal: renewal))
            host.view.accessibilityViewIsModal = true
            let page = UIWindow(windowScene: scene)
            page.windowLevel = window.windowLevel + 1
            page.overrideUserInterfaceStyle = window.overrideUserInterfaceStyle
            page.rootViewController = host
            source = window
            current = renewal
            presentation = page
            window.endEditing(true)
            page.makeKeyAndVisible()
        }

        private func close() {
            guard let page = presentation else { return }
            let restore = page.isKeyWindow
            let scene = page.windowScene
            presentation = nil
            current = nil
            page.isHidden = true
            page.rootViewController = nil
            page.windowScene = nil
            if restore, let source, !source.isHidden, source.windowScene === scene,
               scene?.keyWindow == nil {
                source.makeKey()
            }
            source = nil
        }
    }
}

private struct PrivacyRenewalPage: View {
    @ObservedObject var renewal: PrivacyRenewal

    var body: some View {
        panel
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CouliColor.backgroundCanvas.ignoresSafeArea())
            .accessibilityAddTraits(.isModal)
    }

    @ViewBuilder private var panel: some View {
        switch renewal.phase {
        case .idle: EmptyView()
        case .loading, .submitting:
            ProgressView(renewal.phase == .loading ? ShellDraftTexts.loadingPolicy : ShellDraftTexts.sendingConsent)
                .accessibilityIdentifier("privacy.renewal.progress")
        case .reading:
            if let article = renewal.article {
                NavigationStack {
                    BundledAgreementView(document: article, draft: false, current: true)
                        .safeAreaInset(edge: .bottom) {
                            CouliButton(
                                ShellDraftTexts.continueReview,
                                fillsWidth: true,
                                action: renewal.finishedReading
                            )
                            .accessibilityIdentifier("privacy.renewal.read")
                            .padding(CouliSpacing.s4)
                            .background(CouliColor.backgroundSurface)
                        }
                        .accessibilityAction(.escape, renewal.finishedReading)
                }
            }
        case .first, .second, .unavailable, .unconfirmed:
            CouliColor.backgroundCanvas
                .couliDialog(isPresented: true) { dialog }
        }
    }

    private var dialog: CouliDialog {
        switch renewal.phase {
        case .second:
            SecondNoticeDialog(
                onAgree: renewal.agree, onStillDisagree: renewal.stillDisagree, onOpen: renewal.open
            ).dialog
        case .unavailable, .unconfirmed:
            CouliDialog(
                title: ShellDraftTexts.renewalTitle,
                centeredTitle: true,
                primary: CouliDialogAction(ShellDraftTexts.reloadPolicy, action: renewal.retry),
                secondary: CouliDialogAction(DefaultTexts.text("privacy.btn.disagree") ?? "", action: renewal.disagree)
            ) {
                Text(verbatim: renewal.phase == .unavailable ? ShellDraftTexts.policyUnavailable : ShellDraftTexts
                    .consentUnconfirmed)
                    .couliFont(.body)
                    .foregroundColor(CouliColor.textSecondary)
            }
        default:
            LaunchPrivacyDialog(
                onAgree: renewal.agree, onDisagree: renewal.disagree, onOpen: renewal.open, renewing: true
            ).dialog
        }
    }
}

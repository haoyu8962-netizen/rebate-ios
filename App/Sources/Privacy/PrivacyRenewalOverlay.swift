import DesignSystem
import Generated
import SwiftUI

/// 保护被服务端暂停的页面。打开新版正文时仍保留原导航栈，拒绝后的退栈交给 Router 统一处理。
struct PrivacyRenewalOverlay: ViewModifier {
    @ObservedObject var renewal: PrivacyRenewal

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!renewal.active)
            .accessibilityHidden(renewal.active)
            .overlay {
                if renewal.active {
                    panel
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(CouliColor.backgroundCanvas.ignoresSafeArea())
                        .accessibilityAddTraits(.isModal)
                }
            }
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

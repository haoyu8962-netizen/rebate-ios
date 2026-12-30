import DesignSystem
import SwiftUI
import Trade

/// 执行器在一次授权说明内可切换 busy。展示身份固定到原弹窗票据，避免旧半屏的回调操作下一次购买。
struct PurchaseAuthorization: Identifiable {
    let id: UInt64
    let platform: String
    let actions: PurchaseDialogActions
}

struct PurchaseAuthorizationSheet: View {
    @ObservedObject var controller: OpenPurchaseController
    let presentation: PurchaseAuthorization
    let text: PurchaseText
    let title: String
    let lines: [String]
    @AccessibilityFocusState private var titleFocused: Bool
    @Environment(\.dynamicTypeSize) private var size

    private var busy: Bool {
        guard controller.state.dialogTicket?.serial == presentation.id,
              case let .authSheet(_, busy) = controller.state.dialog else { return true }
        return busy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s4) {
            ScrollView {
                VStack(alignment: .leading, spacing: CouliSpacing.s4) {
                    heading
                    BulletList(lines: lines, style: .body)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(action: presentation.actions.authorize) {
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
            .disabled(busy)
            .accessibilityIdentifier("purchase.auth.go")
        }
        .padding(.horizontal, CouliSpacing.s5)
        .padding(.top, CouliSpacing.s6)
        .padding(.bottom, CouliSpacing.s4)
        .frame(maxWidth: PurchaseLayout.maxContentWidth)
        .presentationDetents(size.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(busy)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purchase.authSheet")
        .accessibilityAction(.escape) {
            if !busy {
                presentation.actions.dismiss()
            }
        }
        .onAppear { titleFocused = true }
    }

    private var heading: some View {
        HStack(alignment: .top, spacing: CouliSpacing.s3) {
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
            Button(action: presentation.actions.dismiss) {
                Image(systemName: "xmark")
                    .frame(minWidth: CouliHitTarget.minimum, minHeight: CouliHitTarget.minimum)
                    .contentShape(Rectangle())
            }
            .disabled(busy)
            .accessibilityLabel(Text(verbatim: text.text(PurchaseKeys.close)))
        }
    }
}

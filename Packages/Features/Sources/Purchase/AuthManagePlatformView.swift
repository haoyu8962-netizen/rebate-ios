import DesignSystem
import SwiftUI
import Trade

/// 平台自己的读屏焦点只存活在这一行，用户移到另一行或离开页面后不再追焦。
struct AuthManagePlatformView: View {
    let row: AuthManageRow
    let text: PurchaseText
    let progress: String?
    let enabled: Bool
    let active: Bool
    let authorize: () -> Void
    let contact: () -> Void

    private enum Target: Hashable {
        case summary, authorize, purpose
    }

    @AccessibilityFocusState private var focused: Target?

    private var name: String {
        text.platformName(row.platform)
    }

    private var status: String {
        text.text(row.authorized ? PurchaseKeys.manageAuthorized : PurchaseKeys.manageUnauthorized)
    }

    private var announcement: String {
        [name, status, progress].compactMap(\.self).joined(separator: " ")
    }

    private var canAuthorize: Bool {
        row.canAuthorize && progress == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s2) {
                summary
                if canAuthorize {
                    let title = text.text(PurchaseKeys.authGo)
                    CouliButton(
                        title, kind: .secondary, size: .compact, isEnabled: enabled,
                        accessibilityLabel: title + " " + name, mutedWhenDisabled: true, action: authorize
                    )
                    .accessibilityIdentifier("authManage.authorize." + row.platform)
                    .accessibilityFocused($focused, equals: .authorize)
                    .couliFlowPushTrailing(.inlineOnly)
                }
            }
            if row.blocked {
                blocked
            } else if !row.authorized {
                Text(verbatim: text.text("auth_manage.purpose", platform: row.platform))
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("authManage.purpose." + row.platform)
                    .accessibilityFocused($focused, equals: .purpose)
            }
        }
        .padding(.vertical, CouliSpacing.s2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .onChange(of: row.blocked) { blocked in
            if active, blocked {
                CouliStatusAnnouncer.polite(name + " " + text.text(PurchaseKeys.manageBlocked, platform: row.platform))
            }
        }
        .onChange(of: announcement) { value in
            guard active else { return }
            let next: Target = canAuthorize ? .authorize : .summary
            if let focused, focused != next {
                self.focused = next
            } else if progress != nil || row.authorized {
                // 非本平台的焦点不动。焦点仍在状态上时也要读出更新。
                CouliStatusAnnouncer.polite(value)
            }
        }
    }

    private var summary: some View {
        CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s1) {
            HStack(spacing: CouliSpacing.s2) {
                PlatformIcon(platformCode: row.platform, size: .select)
                Text(verbatim: name)
                    .couliFont(.body, weight: .couliSemibold)
                    .foregroundColor(CouliColor.textPrimary)
            }
            if row.authorized {
                HStack(spacing: CouliSpacing.s1) {
                    CouliIconView(.check, size: CouliComponentMetric.iconSmall, relativeTo: .footnote)
                        .accessibilityHidden(true)
                    Text(verbatim: status)
                }
                .couliFont(.footnote)
                .foregroundColor(CouliColor.statusSuccessText)
                .padding(.vertical, CouliSpacing.s1)
                .padding(.horizontal, CouliSpacing.s2)
                .background(Capsule().fill(CouliColor.statusSuccessBackground))
            } else {
                Text(verbatim: status)
                    .couliFont(.footnote)
                    .foregroundColor(CouliColor.textSecondary)
            }
            if let progress {
                HStack(spacing: CouliSpacing.s2) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: progress)
                        .couliFont(.footnote)
                        .foregroundColor(CouliColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .couliFlowPushTrailing(.inlineOnly)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: announcement))
        .accessibilityIdentifier("authManage.status." + row.platform)
        .accessibilityFocused($focused, equals: .summary)
    }

    private var blocked: some View {
        let title = text.text(PurchaseKeys.contact)
        let message = text.text(PurchaseKeys.manageBlocked, platform: row.platform)
        return CouliFlowLayout(horizontalSpacing: CouliSpacing.s2, verticalSpacing: CouliSpacing.s2) {
            Label {
                Text(verbatim: message)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .couliFont(.footnote)
            .foregroundColor(CouliColor.statusErrorText)
            .accessibilityIdentifier("authManage.blocked." + row.platform)
            CouliButton(
                title,
                kind: .secondary,
                size: .compact,
                accessibilityLabel: title + " " + name,
                action: contact
            )
            .accessibilityIdentifier("authManage.contact." + row.platform)
            .couliFlowPushTrailing(.inlineOnly)
        }
    }
}

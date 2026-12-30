import DesignSystem
import ProductSearch
import SwiftUI
import Trade

struct PurchaseSheetItem: Identifiable {
    enum Kind {
        case auth(String, title: String)
        case tip(String)
    }

    let ticket: PurchaseDialogTicket
    let kind: Kind
    let actions: PurchaseDialogActions
    var id: UInt64 {
        ticket.serial
    }
}

struct PurchaseSheet: View {
    @ObservedObject var controller: OpenPurchaseController
    let text: PurchaseText
    let item: PurchaseSheetItem

    /// 同一张授权票据请求中禁止重复确认和关闭，结束后随执行器变更，不沿用首次呈现的 busy 值。
    private var busy: Bool {
        guard controller.state.dialogTicket == item.ticket else { return true }
        if case let .authSheet(_, value) = controller.state.dialog {
            return value
        }
        return false
    }

    var body: some View {
        sheet
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .accessibilityAction(.escape) { item.actions.dismiss() }
    }

    @ViewBuilder private var sheet: some View {
        let actions = item.actions
        switch item.kind {
        case let .auth(platform, title):
            // 标题约 20/700、标题前 32 平台官方图标（内置图、不改色、读屏隐藏；G-D14）
            CouliSheet(
                title: title,
                closeLabel: text.text(PurchaseKeys.close),
                titleStyle: .prominent,
                titleLeading: PlatformIcon.hasBuiltinImage(platform)
                    ? AnyView(PlatformIcon(platformCode: platform, size: .sheet)) : nil,
                closeID: "purchase.auth.close",
                systemPresentation: true,
                onClose: actions.dismiss
            ) {
                BulletBox(
                    reason: text.text(PurchaseKeys.authReason, platform: platform),
                    privacy: text.text(PurchaseKeys.authPrivacy, platform: platform),
                    note: platform == "taobao" ? text.text(PurchaseKeys.authRebindNote) : nil
                )
            } actions: {
                CouliButton(text.text(PurchaseKeys.authGo), isLoading: busy, isEnabled: !busy, fillsWidth: true) {
                    actions.authorize()
                }
                .accessibilityIdentifier("purchase.auth.go")
            }
            .accessibilityIdentifier("purchase.authSheet")
        case let .tip(platform):
            // 标题约 20/700、两行圆点正文 17、无右上关闭（画板 ProductJumpTip-v2；Android b r1 S2-5；评审 r1 S2-2）
            CouliSheet(
                title: text.text(PurchaseKeys.jumpTipTitle),
                closeLabel: text.text(PurchaseKeys.close),
                titleStyle: .prominent,
                showsClose: false,
                systemPresentation: true,
                onClose: actions.dismiss
            ) {
                VStack(alignment: .leading, spacing: CouliSpacing.s2) {
                    PurchaseBullet(line: text.text(PurchaseKeys.jumpTipLine1), style: .body)
                    PurchaseBullet(line: text.text(PurchaseKeys.jumpTipLine2), style: .body)
                }
            } actions: {
                CouliButton(text.text(PurchaseKeys.jumpTipGo, platform: platform), fillsWidth: true) {
                    actions.confirm()
                }
                .accessibilityIdentifier("purchase.jumpTip.go")
            }
            .accessibilityIdentifier("purchase.jumpTip")
        }
    }
}

/// 授权说明只有两个必选项和一个淘宝补充项。固定视图避免半屏过渡时 SwiftUI 异步求值
/// ForEach 行闭包，触发 Swift 6 主线程隔离断言。每条仍单独朗读。
private struct BulletBox: View {
    let reason: String
    let privacy: String
    let note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            PurchaseBullet(line: reason)
            PurchaseBullet(line: privacy)
            if let note {
                PurchaseBullet(line: note)
            }
        }
        .padding(CouliSpacing.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CouliRadius.card, style: .continuous).fill(CouliColor.backgroundMuted)
        )
    }
}

/// 圆点说明行，授权说明 14、下单须知 17。
private struct PurchaseBullet: View {
    let line: String
    var style: CouliTextStyle = .footnote

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: CouliSpacing.s2) {
            Circle()
                .fill(CouliColor.textSecondary)
                .frame(width: CouliPendingTokenMetric.purchaseBullet, height: CouliPendingTokenMetric.purchaseBullet)
                .accessibilityHidden(true)
            Text(verbatim: line)
                .couliFont(style)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

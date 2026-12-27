import DesignSystem
import SwiftUI
import Trade

/// 同一次渲染的标题、价格、按钮和票据一起交给系统，避免卡片刷新后按旧价格确认新请求。
struct PurchaseConfirmation {
    let title: String
    let message: String
    let cancel: String
    let proceed: String
    let actions: PurchaseDialogActions
}

extension PurchaseOverlay {
    func confirmation(_ actions: PurchaseDialogActions) -> PurchaseConfirmation? {
        guard state.dialogTicket != nil else { return nil }
        let title: String
        let message: String
        switch state.dialog {
        case let .confirmPrice(oldFen, newFen, rebateGone, coupon):
            title = text.text(coupon ? PurchaseKeys.couponGoneTitle : PurchaseKeys.priceChangedTitle)
            message = priceLines(old: oldFen, new: newFen, rebateGone: rebateGone)
        case let .confirmRebateGone(priceFen, oldFen):
            title = text.text(PurchaseKeys.rebateGoneTitle)
            message = text.rebateGoneBody(
                newFen: priceFen, oldFen: oldFen, before: controller.cardBeforeResponse, after: state.card ?? [:]
            )
        default:
            return nil
        }
        return PurchaseConfirmation(
            title: title, message: message, cancel: text.text(PurchaseKeys.cancel),
            proceed: text.text(PurchaseKeys.continueBuy), actions: actions
        )
    }

    /// 旧卡与本次响应分别决定口径。未补齐券额时不猜「券后」或「售价」，未知金额不补成零。
    private func priceLines(old: Int64?, new: Int64?, rebateGone: Bool) -> String {
        let before = text.beforeLine(controller.cardBeforeResponse)
        let after = text.nowLine(state.card ?? [:])
        // 系统提示正文会忽略 Text 上的自定义读屏名。直接提供带单位的金额，避免旁白将 ¥ 读成日元。
        var lines = [
            before + (old.map { " " + CouliFormat.moneySpoken(fen: $0) } ?? ""),
            after + (new.map { " " + CouliFormat.moneySpoken(fen: $0) } ?? ""),
        ]
        if rebateGone {
            lines += [text.text(PurchaseKeys.rebateGoneLine), text.text(PurchaseKeys.rebateGoneNote)]
        }
        lines.append(text.text(PurchaseKeys.priceAsk))
        return lines.joined(separator: "\n")
    }
}

struct PurchaseConfirmationAlert: ViewModifier {
    let item: PurchaseConfirmation?

    func body(content: Content) -> some View {
        content.alert(Text(verbatim: item?.title ?? ""), isPresented: presentation, presenting: item) { data in
            Button(role: .cancel, action: data.actions.dismiss) { Text(verbatim: data.cancel) }
                .accessibilityIdentifier("purchase.dialog.cancel")
            Button(action: data.actions.confirm) { Text(verbatim: data.proceed) }
                .accessibilityIdentifier("purchase.dialog.continue")
        } message: { data in
            Text(verbatim: data.message)
        }
    }

    /// 兼顾系统擦除等无按钮关闭。让按钮先执行，后到的关闭仅可取消原票据。
    var presentation: Binding<Bool> {
        Binding(get: { item != nil }, set: { presented in
            guard !presented, let item else { return }
            Task { @MainActor in item.actions.dismiss() }
        })
    }
}

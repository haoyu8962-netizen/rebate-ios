import DesignSystem
import ProductSearch
import SwiftUI
import Trade

/// 同一次渲染的标题、价格、按钮和票据一起交给系统，避免卡片刷新后按旧价格确认新请求。
struct PurchaseConfirmation {
    let title: String
    let message: String
    let cancel: String
    enum Buttons: Equatable {
        case price(proceed: String)
        case authorization(retry: String, noRebate: String)
        case blocked(contact: String, noRebate: String)
    }

    let buttons: Buttons
    let actions: PurchaseDialogActions
    let rateLimited: Bool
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
        case let .authDeclined(platform, failed) where !controller.requiresAttributedJump:
            return PurchaseConfirmation(
                title: text.text(failed ? PurchaseKeys.authFailedTitle : PurchaseKeys.authDeclinedTitle),
                message: text.text(failed ? PurchaseKeys.authFailedBody : PurchaseKeys.authDeclinedBody,
                                   platform: platform),
                cancel: text.text(PurchaseKeys.notNow),
                buttons: .authorization(
                    retry: text.text(PurchaseKeys.retry),
                    noRebate: text.text(PurchaseKeys.buyNoRebate)
                ),
                actions: actions, rateLimited: state.rateLimited
            )
        case let .notice(key, trace, true, true, false) where !controller.requiresAttributedJump:
            return PurchaseConfirmation(
                title: text.withTrace(key ?? SearchErrorText.genericKey, platform: platform, traceId: trace),
                message: "", cancel: text.text(PurchaseKeys.notNow),
                buttons: .blocked(
                    contact: text.text(PurchaseKeys.contact),
                    noRebate: text.text(PurchaseKeys.buyNoRebate)
                ),
                actions: actions, rateLimited: state.rateLimited
            )
        default:
            return nil
        }
        return PurchaseConfirmation(
            title: title, message: message, cancel: text.text(PurchaseKeys.cancel),
            buttons: .price(proceed: text.text(PurchaseKeys.continueBuy)), actions: actions,
            rateLimited: state.rateLimited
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
            switch data.buttons {
            case let .price(proceed):
                cancel(data, id: "purchase.dialog.cancel")
                Button(action: data.actions.confirm) { Text(verbatim: proceed) }
                    .accessibilityIdentifier("purchase.dialog.continue")
            case let .authorization(retry, noRebate):
                Button(action: data.actions.retry) { Text(verbatim: retry) }
                    .disabled(data.rateLimited)
                    .accessibilityIdentifier("purchase.auth.retry")
                plainPurchase(data, title: noRebate, id: "purchase.auth.noRebate")
                cancel(data, id: "purchase.auth.cancel")
            case let .blocked(contact, noRebate):
                Button(action: data.actions.contact) { Text(verbatim: contact) }
                    .accessibilityIdentifier("purchase.notice.contact")
                plainPurchase(data, title: noRebate, id: "purchase.notice.noRebate")
                cancel(data, id: "purchase.notice.cancel")
            }
        } message: { data in
            if !data.message.isEmpty {
                Text(verbatim: data.message)
            }
        }
    }

    private func cancel(_ data: PurchaseConfirmation, id: String) -> some View {
        Button(role: .cancel, action: data.actions.dismiss) { Text(verbatim: data.cancel) }
            .accessibilityIdentifier(id)
    }

    private func plainPurchase(_ data: PurchaseConfirmation, title: String, id: String) -> some View {
        Button(action: data.actions.noRebate) { Text(verbatim: title) }
            .disabled(data.rateLimited)
            .accessibilityIdentifier(id)
    }

    /// 兼顾系统擦除等无按钮关闭。让按钮先执行，后到的关闭仅可取消原票据。
    var presentation: Binding<Bool> {
        Binding(get: { item != nil }, set: { presented in
            guard !presented, let item else { return }
            Task { @MainActor in item.actions.dismiss() }
        })
    }
}

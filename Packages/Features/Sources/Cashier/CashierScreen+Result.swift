import CashierCore
import DesignSystem
import Generated
import SwiftUI

extension CashierScreen {
    @ViewBuilder var result: some View {
        if state.stage == .checking || state.stage == .cancelling {
            ProgressView().accessibilityLabel(Text(verbatim: text("confirming")))
        }
        switch state.stage {
        case .paid:
            paidNotice
        case .closed:
            notice(title: text("closed"), detail: text(state.closedAfterCancellation ? "cancelled" : "closed_detail"))
        case .stale, .disabled:
            notice(title: text("unavailable"), detail: text("recheck"), warning: true)
        case .cancelPending, .cancelling:
            notice(title: text("cancelling"), detail: text("check_later"))
        case .switchPending:
            notice(title: text("switch_pending"), detail: text("switch_wait"))
        default:
            notice(title: text("confirming"), detail: text("check_later"))
        }
        if state.lookupFailed {
            note(text("lookup_failed"))
        }
        if let order = state.order, state.stage != .disabled {
            orderDetails(order)
        }
    }

    @ViewBuilder private var paidNotice: some View {
        if let order = state.order, order.refundedFen > 0 {
            let full = order.refundedFen == order.amountFen
            notice(title: text(full ? "refunded" : "partial_refund"),
                   detail: text("refund_amount") + CouliFormat.money(fen: order.refundedFen))
        } else {
            notice(title: text("paid"), detail: text("paid_amount"))
        }
    }

    private func orderDetails(_ order: CashierOrder) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s3) {
            detail("content", controller.quote.title)
            detail("amount", CouliFormat.money(fen: order.amountFen))
            detail("method_label", copy.channel(order.channel))
            if let time = order.paid {
                detail("paid_at", CashierCopy.minute(time))
            }
            if let time = order.closed {
                detail("closed_at", CashierCopy.minute(time))
            }
            Divider()
            detail("id", order.id)
            CouliButton(text("copy"), kind: .text, leadingIcon: .copy, action: controller.copyID)
                .accessibilityIdentifier("cashier.copy")
        }
        .padding(CouliSpacing.s4)
        .couliCard()
    }

    private func detail(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s1) {
            note(text(label))
            Text(verbatim: value)
                .couliFont(.body)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder var resultActions: some View {
        if state.stage.allowsRefresh || state.stage == .waitingForSDK {
            CouliButton(text("refresh"), isEnabled: !gate.blocked, fillsWidth: true) {
                if state.stage == .waitingForSDK {
                    controller.checkAfterReturn()
                } else {
                    controller.refresh()
                }
            }
            .accessibilityIdentifier("cashier.refresh")
        }
        if state.stage == .paid {
            note(text("delivery"))
        } else if !state.stage.settled {
            note(text("leave"))
        }
        CouliButton(text(state.stage == .paid ? "done" : "back"),
                    kind: state.stage.settled ? .primary : .secondary, fillsWidth: true) {
            dismiss()
        }
        if state.stage == .closed || state.stage == .stale {
            CouliButton(text("help"), kind: .text, action: controller.contactSupport)
        }
    }
}

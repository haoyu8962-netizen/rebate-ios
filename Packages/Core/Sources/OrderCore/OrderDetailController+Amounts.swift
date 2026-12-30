import CouliNetwork
import Foundation

public extension OrderDetailController {
    var amountTicket: OrderAmountTicket? {
        guard !left, !cleared, !snapshot.refreshing, !snapshot.blocked,
              snapshot.phase == .content || snapshot.phase == .stale,
              let row = snapshot.detail?.summary, row.orderId == orderId,
              OrderAmountProjection(row, surface: .detail).failed, !snapshot.amountReads.busy.contains(orderId)
        else { return nil }
        return OrderAmountTicket(
            page: ObjectIdentifier(self), owner: owner, round: seq, generation: detailRevision, row: row,
            previous: snapshot.amountReads.attempts[orderId]
        )
    }

    func retryAmount(
        _ ticket: OrderAmountTicket, visible: @escaping @MainActor () -> Bool,
        unavailable: @escaping @MainActor () -> Void = {}, success: @escaping @MainActor () -> Void
    ) {
        guard ticket == amountTicket else { return }
        let update = amountList?()?.amountUpdate(for: ticket.row, owner: ticket.owner)
        startAmount(ticket, visible: { page in
            !page.left && !page.cleared && page.seq == ticket.round &&
                page.detailRevision == ticket.generation && page.snapshot.detail?.summary == ticket.row && visible()
        }, settle: { page, result in
            guard var detail = page.snapshot.detail else { return }
            guard let response = OrderAmountRead.response(result),
                  let patched = OrderAmountProjection.patch(detail.summary, with: response, surface: .detail) else {
                page.showAmountFailure(result, unavailable: unavailable)
                return
            }
            // 只更新本次可见的金额。不以一次局部补取延长整单缓存的有效期。
            detail.summary = patched
            page.snapshot.detail = detail
            update?(patched)
            success()
        })
    }

    private func showAmountFailure(_ result: ApiResult, unavailable: @MainActor () -> Void) {
        guard let error = OrderAmountRead.error(result, gate: gate) else { return }
        if error.actionRaw == OrderErrorKind.empty30701 {
            snapshot.detail = nil
            snapshot.staleAt = nil
            snapshot.error = error
            snapshot.phase = .empty
            unavailable()
        } else {
            toast(error)
        }
    }
}

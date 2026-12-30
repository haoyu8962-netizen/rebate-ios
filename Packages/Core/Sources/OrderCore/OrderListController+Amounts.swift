import CouliNetwork
import Foundation

public extension OrderListController {
    func amountTicket(_ item: OrderSummary) -> OrderAmountTicket? {
        guard !left, !snapshot.refreshing, !snapshot.blocked, !snapshot.identityPending,
              snapshot.phase == .content || snapshot.phase == .stale,
              item.isShare == (snapshot.query.scope == OrderQuery.shareScope),
              OrderAmountProjection(item, surface: .list).failed, !snapshot.amountReads.busy.contains(item.orderId)
        else { return nil }
        return OrderAmountTicket(
            page: ObjectIdentifier(self), owner: owner, round: snapshot.query.round,
            generation: snapshot.amountReads.generation, row: item,
            previous: snapshot.amountReads.attempts[item.orderId]
        )
    }

    /// 聚焦和滚动都不触发补取。每个订单可分别重试，同一笔只能有一个在途请求。
    func retryAmount(
        _ ticket: OrderAmountTicket, visible: @escaping @MainActor () -> Bool,
        canNotify: @escaping @MainActor () -> Bool = { true },
        success: @escaping @MainActor () -> Void
    ) {
        let row = ticket.row
        guard ticket == amountTicket(row) else { return }
        startAmount(ticket, visible: { page in
            !page.left && page.snapshot.query.round == ticket.round &&
                page.snapshot.amountReads.generation == ticket.generation &&
                page.snapshot.items.contains(row) && visible()
        }, settle: { page, result in
            guard let index = page.snapshot.items.firstIndex(of: row) else { return }
            guard let response = OrderAmountRead.response(result),
                  let patched = OrderAmountProjection.patch(row, with: response, surface: .list) else {
                if canNotify(), let error = OrderAmountRead.error(result, gate: page.gate) {
                    page.toast(error)
                }
                return
            }
            page.snapshot.items[index] = patched
            if canNotify() {
                success()
            }
        })
    }

    /// 详情和列表是两份投影。只在原列表、原轮次、原行仍未被更新时同步同名金额，不覆盖新列表。
    internal func amountUpdate(for summary: OrderSummary,
                               owner source: OrderOwner) -> (@MainActor (OrderSummary) -> Void)? {
        guard !left, !snapshot.refreshing, owner == source,
              let row = snapshot.items.first(where: { $0.orderId == summary.orderId }),
              row.isShare == (snapshot.query.scope == OrderQuery.shareScope),
              OrderAmountProjection.sameOrder(row, summary),
              row.payAmountFen == summary.payAmountFen, row.estRebateFen == summary.estRebateFen else { return nil }
        let round = snapshot.query.round
        let generation = snapshot.amountReads.generation
        return { [weak self] response in
            guard let self, !left, owner == source, ownerCurrent, snapshot.query.round == round,
                  snapshot.amountReads.generation == generation,
                  let index = snapshot.items.firstIndex(of: row),
                  let patched = OrderAmountProjection.patch(row, with: response, surface: .list) else { return }
            snapshot.items[index] = patched
        }
    }
}

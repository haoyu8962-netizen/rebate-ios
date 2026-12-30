import DesignSystem
import OrderCore
import SwiftUI

/// 只记录当前列表发起的操作。进页、恢复锚点和重新挂载不能认领上一次的播报。
struct OrderReadingTicket {
    let controller: ObjectIdentifier
    let round: Int
    let read: Int
    enum Kind { case automatic, first, next }
    let kind: Kind
}

extension OrdersScreen {
    func retryStale(_ round: Int) {
        guard config.live, controller.snapshot.phase == .stale, controller.snapshot.query.round == round else { return }
        trackFirst(controller.retryPage())
    }

    func retryNext(_ sequence: Int) {
        guard config.live, controller.readSequence == sequence, controller.snapshot.phase == .content,
              controller.snapshot.pageError != nil, controller.retryPage() else { return }
        rememberRead(.next)
    }

    func loadNext() {
        guard controller.loadMore(), !config.anchor.restoring else { return }
        rememberRead(.next)
    }

    func refreshOrders() async {
        await controller.refreshAndWait(onStart: rememberFirst)
    }

    /// 仅清除输入框草稿也会返回成功。没有发起读取时，保留已有的翻页播报。
    func trackFirst(_ action: @autoclosure () -> Bool) {
        let before = controller.readSequence
        if action(), controller.readSequence != before {
            rememberFirst()
        }
    }

    func rememberFirst() {
        rememberRead(.first)
    }

    /// 只有启动真正发起的第一页可领取离线提示，已显示数据的重挂不会再播。在线首读保持安静。
    func startList() {
        let previous = controller.readSequence
        controller.start()
        if controller.readSequence != previous {
            rememberRead(.automatic)
        }
    }

    private func rememberRead(_ kind: OrderReadingTicket.Kind) {
        guard isShowingList, config.live, !controller.snapshot.identityPending else { return }
        reading = OrderReadingTicket(
            controller: ObjectIdentifier(controller), round: controller.snapshot.query.round,
            read: controller.readSequence, kind: kind
        )
    }

    func announceRead(_ state: OrderListSnapshot) {
        guard let ticket = reading else { return }
        guard ticket.controller == ObjectIdentifier(controller), state.query.round == ticket.round,
              controller.readSequence == ticket.read, !state.identityPending, isShowingList, config.live else {
            reading = nil
            return
        }
        guard !state.refreshing, !state.loadingMore, state.phase != .loading else { return }
        reading = nil
        // 失败时由轻提示、整页错误或页尾播报。旧数据仍在、或收到取消，都不代表读取成功。
        if ticket.kind == .automatic, state.phase != .stale {
            return
        }
        // 翻页与单笔金额可同时返回。金额失败的轻提示不影响已由该序号确认的翻页成功。
        guard state.successfulRead == ticket.read, ticket.kind == .next || state.toast == nil, state.pageError == nil,
              config.sheet == nil, let message = readResult(state, next: ticket.kind == .next) else { return }
        CouliStatusAnnouncer.polite(message)
    }

    private func readResult(_ state: OrderListSnapshot, next: Bool) -> String? {
        switch state.phase {
        case .stale:
            guard let at = state.staleAt else { return nil }
            return texts.format(
                OrderKeys.staleData, ["time": CouliFormat.timeListPast(epochMillis: at, nowEpochMillis: config.now())]
            )
        case .content:
            if state.endReached, state.query.keyword != nil {
                return texts.format(OrderKeys.searchFound, ["n": String(state.items.count)])
            }
            return texts.text(next && state.endReached ? OrderKeys.end : OrderKeys.refreshed)
        case .empty:
            return texts.text(emptyTitleKey(state.query))
        default:
            return nil
        }
    }

    private func emptyTitleKey(_ query: OrderQuery) -> String {
        if query.hasFilters {
            return OrderKeys.emptyFiltered
        }
        if query.keyword != nil {
            return OrderKeys.searchNone
        }
        return query.scope == OrderQuery.shareScope ? OrderKeys.emptyShareTitle : OrderKeys.emptySelfTitle
    }
}

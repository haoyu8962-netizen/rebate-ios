import Agent
import AgentCore
import DesignSystem
import Foundation
import Generated
import OrderCore
import WalletCore

enum AgentCardAction: Equatable {
    case login, bindPhone, service
    case order(String)
    case guide(String)
}

/// 把 AI 卡片换成显示内容。状态、原因、月份和提现标题都复用订单页、钱包页的取词，不另写口径。
struct AgentCardBuilder {
    let hidden: Bool
    var now: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    let act: (AgentCardAction) -> Void

    private let orders = AppOrderTexts()
    private let wallet = WalletDraftTexts()

    init(hidden: Bool, now: (() -> Int64)? = nil, act: @escaping (AgentCardAction) -> Void) {
        self.hidden = hidden
        self.act = act
        if let now {
            self.now = now
        }
    }

    private func text(_ key: String) -> String {
        AgentDraftTexts.page[key] ?? DefaultTexts.text(key) ?? ""
    }

    private func button(_ key: String, _ action: AgentCardAction) -> AgentCardContent.CardButton {
        .init(text(key)) { act(action) }
    }

    func content(_ card: AgentInfoCard) -> AgentCardContent? {
        switch card {
        case .login:
            .prompt(icon: .user, title: text("agent.card.auth_required.title_login"), detail: nil,
                    button: button("agent.login", .login))
        case .bindPhone:
            .prompt(icon: .user, title: text("agent.card.auth_required.title_bind_phone"), detail: nil,
                    button: button("agent.bind_phone", .bindPhone))
        case .service:
            .prompt(icon: .headset, title: text("agent.card.handoff.title"), detail: text("agent.card.handoff.desc"),
                    button: button("agent.card.handoff.title", .service))
        case let .guide(route, key):
            guide(route, key)
        case let .order(order):
            .order(content(order), hidden: hidden, button: button("agent.draft.view_order", .order(order.orderID)))
        case let .earnings(earnings):
            if let earnings {
                .earnings(content(earnings), hidden: hidden, buttons: walletButtons)
            } else {
                .earningsHistory(text("agent.earnings.history"), buttons: walletButtons)
            }
        }
    }

    private var walletButtons: [AgentCardContent.CardButton] {
        [button("agent.earnings.open_records", .guide("WithdrawRecords")),
         button("agent.earnings.open_wallet", .guide("Wallet"))]
    }

    private func guide(_ route: String, _ key: String) -> AgentCardContent? {
        let title = text(key)
        guard !title.isEmpty else { return nil }
        let icons: [String: CouliIcon] = [
            "Wallet": .wallet, "WithdrawRecords": .ledger, "AuthManage": .link,
            "OrderList": .orders, "InviteShare": .invite, "Messages": .bell,
        ]
        return .prompt(icon: icons[route] ?? .info, title: title, detail: nil,
                       button: button("agent.guide.open", .guide(route)))
    }

    private func content(_ order: AgentOrderInfo) -> AgentCardContent.Order {
        // 借用订单页的判定：哪些状态显示「预估返」由 OrderAmountCells 定，这里不重写。
        let summary = OrderJSON.lenientSummary([
            "display_status": order.status, "platform": order.platform, "title": order.title ?? NSNull(),
            "is_other_product": order.isOtherProduct, "est_rebate_fen": order.rebateFen ?? NSNull(),
        ])
        let title = OrderTitleImage.view(summary)
        let cell = OrderAmountCells.view(summary).right.flatMap { $0.labelKey == OrderAmountCells.estKey ? $0 : nil }
        let month = CreditPeriodText.monthText(order.creditPeriod, nowMs: now())
        let tag = orders.text("platform.tag." + order.platform)
        return .init(
            platform: tag.isEmpty ? orders.text("platform." + order.platform) : tag, platformCode: order.platform,
            title: title.title ?? title.titleKey.map(orders.text),
            status: orders.text(OrderStatusText.view(summary.displayStatus).labelKey),
            reason: order.reason.map { orders.text("order_reason.\($0).title") }.flatMap { $0.isEmpty ? nil : $0 },
            rebate: cell.flatMap { cell in
                cell.fen.map { AmountNote(orders.text(cell.labelKey) + " ", amountFen: $0) }
            },
            period: month.map { orders.format(CreditPeriodText.waitingKey, ["credit_period": $0]) }
        )
    }

    private func content(_ earnings: AgentEarningsInfo) -> AgentCardContent.Earnings {
        // 入账核对中时不写月份（与钱包页同一取舍）。
        let timing: String? = if earnings.overdue {
            wallet.text("wallet.overdue")
        } else {
            CreditPeriodText.monthText(earnings.nextPeriod, nowMs: now()).map {
                wallet.text("wallet.earliest_label") + " " + wallet.format("wallet.earliest", ["month": $0])
            }
        }
        let time = CouliFormat.timeMinute(epochMillis: Int64(earnings.asOf.timeIntervalSince1970 * 1000)).suffix(5)
        let status = earnings.withdrawal.flatMap { withdrawalTitle($0.titleKey) }
        return .init(
            amounts: [
                AmountGridItem(label: wallet.text("wallet.withdrawable"), value: .amount(earnings.withdrawableFen)),
                AmountGridItem(label: wallet.text("wallet.estimated"), value: .amount(earnings.estimatedFen),
                               note: timing.map { AmountNote($0) }, isRebate: true),
            ],
            withdrawalLabel: text("agent.earnings.last_withdrawal"), withdrawalStatus: status,
            withdrawal: earnings.withdrawal.map {
                AmountNote(text("agent.earnings.applied_amount") + " ", amountFen: $0.amountFen)
            },
            updated: text("agent.earnings.updated_at").replacingOccurrences(of: "{time}", with: String(time))
        )
    }

    /// 契约给的是字典键（样例写作 `.label`），本机草稿表同一状态写作 `.title`；都没有时按「处理中」，不显示编码。
    private func withdrawalTitle(_ key: String) -> String {
        let local = key.hasSuffix(".label") ? key.dropLast(6) + ".title" : key
        for candidate in [key, local] where wallet.has(candidate) {
            return wallet.text(candidate)
        }
        return wallet.text("withdrawal_status.UNKNOWN.title")
    }
}

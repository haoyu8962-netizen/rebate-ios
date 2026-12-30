import DesignSystem
import OrderCore
import SwiftUI

/// 金额区单独重试，保留商品、单号、状态与详情入口，不能把重试嵌到整卡按钮里。
struct OrderAmountFailure: View {
    let texts: OrderTexts
    let retry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: CouliSpacing.s2) {
            Text(verbatim: texts.text("state.load_failed.title"))
                .couliFont(.body, weight: .couliSemibold)
                .foregroundColor(CouliColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: texts.text("state.load_failed.desc"))
                .couliFont(.footnote)
                .foregroundColor(CouliColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            CouliButton(texts.text(OrderKeys.stateRetry), kind: .secondary, size: .compact,
                        isEnabled: retry != nil) {
                retry?()
            }
            .accessibilityIdentifier("order.amount.retry")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 窗口从导航栈卸下后，视图状态的写入可能已经失效。把显示期放在独立对象中，待恢复的操作只弱引用它。
@MainActor
final class OrderAmountWindow: ObservableObject {
    @Published private var visit: UUID?

    func show() {
        if visit == nil {
            visit = UUID()
        }
    }

    func hide() {
        visit = nil
    }

    func validator() -> (@MainActor () -> Bool)? {
        guard let visit else { return nil }
        return { [weak self] in self?.visit == visit }
    }
}

extension OrdersScreen {
    func retryAmount(_ item: OrderSummary) -> (() -> Void)? {
        guard let ticket = controller.amountTicket(item), let visible = amountWindow.validator() else { return nil }
        let message = texts.text("order_amount.updated.a11y")
        return { [weak controller, weak config] in
            controller?.retryAmount(ticket, visible: { [weak config] in
                guard let config else { return false }
                return visible() && config.pageCheck() != .stale
            }, canNotify: { [weak config] in
                guard let config else { return false }
                return config.sheet == nil
            }, success: {
                CouliStatusAnnouncer.polite(message)
            })
        }
    }
}

extension OrderDetailScreen {
    var retryAmount: (() -> Void)? {
        guard let ticket = controller.amountTicket, let visible = amountWindow.validator() else { return nil }
        let message = texts.text("order_amount.updated.a11y")
        let gone = texts.text("error.30701")
        return { [weak controller] in
            controller?.retryAmount(ticket, visible: visible, unavailable: {
                CouliStatusAnnouncer.polite(gone)
            }, success: {
                CouliStatusAnnouncer.polite(message)
            })
        }
    }
}

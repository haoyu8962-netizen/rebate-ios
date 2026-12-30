import Cashier

/// 依照 PayCashier、PayConfirming、PayFailed、PaySuccess、PayClosed 的组件验收文案。仅用于测试。
enum CashierDraftCopy {
    static var copy: CashierCopy {
        CashierCopy { key in
            labels[key] ?? messages[key] ?? ""
        }
    }

    static let labels = [
        "cashier.title": "确认支付",
        "cashier.result": "支付结果",
        "cashier.required": "需支付",
        "cashier.channel.wechat_pay": "微信支付",
        "cashier.channel.alipay": "支付宝",
        "cashier.confirm": "确认支付 {amount}",
        "cashier.retry": "重新支付 {amount}",
        "cashier.method": "选择支付方式",
        "cashier.method_label": "支付方式",
        "cashier.amount": "金额",
        "cashier.content": "购买内容",
        "cashier.paid_at": "支付时间",
        "cashier.closed_at": "关闭时间",
        "cashier.id": "支付单编号",
        "cashier.copy": "复制编号",
        "cashier.refresh": "查询结果",
        "cashier.paid": "支付成功",
        "cashier.paid_amount": "已支付 {amount}",
        "cashier.refunded": "已退款",
        "cashier.partial_refund": "部分退款",
        "cashier.refund_amount": "退款金额 ",
        "cashier.cancelling": "正在确认订单是否已取消",
        "cashier.cancel_title": "要取消这笔订单吗？",
        "cashier.cancel": "取消订单",
        "cashier.closed": "订单已关闭",
        "cashier.cancelled": "你已取消这笔订单",
        "cashier.confirming": "正在确认支付结果",
        "cashier.incomplete": "支付没有完成",
        "cashier.busy": "暂时无法发起支付",
        "cashier.unavailable": "暂时无法确认订单",
        "cashier.back": "返回",
        "cashier.done": "完成",
        "cashier.help": "已付款但有疑问？联系客服",
    ]

    static let messages = [
        "cashier.deadline": "请在 {deadline} 前完成支付，超时订单自动关闭",
        "cashier.balance": "返利余额只能提现，不能用来付款",
        "cashier.available": "只显示本机可以使用的支付方式",
        "cashier.keep": "继续用{channel}",
        "cashier.change": "换成{next}",
        "cashier.switch_title": "换成{next}付款？",
        "cashier.switch_detail": "先关闭刚才发起的{channel}订单，关闭成功后才能用{next}付款。如果已经付款，会按已支付处理。",
        "cashier.switch_pending": "正在确认{channel}的结果",
        "cashier.switch_wait": "这笔订单还在确认中。确认前请不要重复付款，也不能换支付方式。",
        "cashier.cancel_detail": "会先查询支付结果。如果已经付款，会按已支付处理。",
        "cashier.closed_detail": "已关闭的订单不能再付款，需要时请重新下单。",
        "cashier.delivery": "购买内容的开通情况以原页面为准。",
        "cashier.leave": "离开本页不影响支付结果。",
        "cashier.check_later": "请稍后查询这笔订单的结果，不要重复付款。",
        "cashier.lookup_failed": "暂时查不到订单，请稍后重试。",
        "cashier.recheck": "请返回原页面核对订单。如已付款，请勿再次支付。",
        "cashier.try_other": "支付服务繁忙，请稍后再试或换一种支付方式。",
        "cashier.try_again": "订单仍在等待付款，可以在 {deadline} 前重试。",
        "cashier.limited": "操作过于频繁，请稍后再试。",
    ]
}

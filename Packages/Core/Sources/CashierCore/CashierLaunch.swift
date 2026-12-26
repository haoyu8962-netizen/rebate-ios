import Foundation
import Generated

/// 仅在当前调起栈帧传给官方 SDK，既不存入订单状态也不参与日志、持久化或页面恢复。
public struct CashierLaunch: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let channel: PayChannel
    public let fields: [String: String]

    public var description: String {
        "CashierLaunch(<redacted>)"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(self, children: [:])
    }

    init?(channel: PayChannel, object: Any?) {
        guard let fields = object as? [String: String],
              fields.values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return nil }
        let keys: Set<String>
        switch channel {
        case .wechatPay:
            keys = ["appid", "partnerid", "prepayid", "package", "noncestr", "timestamp", "sign"]
        case .alipay:
            keys = ["order_str"]
        case .unknown: return nil
        }
        guard Set(fields.keys) == keys else { return nil }
        self.channel = channel
        self.fields = fields
    }
}

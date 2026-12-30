import CashierCore
import DesignSystem
import Foundation
import Generated

/// 由宿主的文案字典供给。页面只能替换经过格式化的金额、时间和渠道名，不展示接口返回的 msg。
public struct CashierCopy {
    let value: (String) -> String

    public init(value: @escaping (String) -> String) {
        self.value = value
    }

    func channel(_ code: PayChannel) -> String {
        value("cashier.channel." + code.rawValue)
    }

    func format(_ key: String, quote: CashierQuote, state: CashierState) -> String {
        let expires = min(quote.expires, state.order?.expires ?? quote.expires)
        return value("cashier." + key)
            .replacingOccurrences(of: "{amount}", with: CouliFormat.money(fen: quote.amountFen))
            .replacingOccurrences(of: "{deadline}", with: Self.minute(expires))
            .replacingOccurrences(of: "{channel}", with: channel(state.selection))
            .replacingOccurrences(of: "{next}", with: state.requestedSwitch.map(channel) ?? "")
    }

    static func minute(_ date: Date) -> String {
        CouliFormat.timeMinute(epochMillis: Int64(date.timeIntervalSince1970 * 1000))
    }
}

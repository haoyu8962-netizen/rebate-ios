@testable import Cashier
import Generated
import XCTest

final class CashierCopyTests: XCTestCase {
    func testUsesContractChannelNamesForTextKeys() {
        let copy = CashierCopy { $0 }
        XCTAssertEqual(copy.channel(.wechatPay), "cashier.channel.wechat_pay")
        XCTAssertEqual(copy.channel(.alipay), "cashier.channel.alipay")
    }
}

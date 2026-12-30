@testable import CashierCore
import CouliNetwork
import Foundation
import Generated
import XCTest

@MainActor
final class TestSeller: CashierSDK, CashierHost {
    var owner: RequestOwnership? = RequestOwnership(account: "test-buyer", generation: 7, epoch: 1)
    var availability = CashierAvailability(enabled: true, registered: ["sandbox"], offeredOnIOS: ["sandbox"],
                                           channels: [.wechatPay, .alipay])
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var installed = Set(PayChannel.allCases)
    var copied: [String] = []
    var contacts = 0
    var callbacks: [@MainActor (CashierReturn) -> Void] = []
    var launches: [PayChannel] = []
    var starts = true

    func available(_ channel: PayChannel) -> Bool {
        installed.contains(channel)
    }

    func start(_ input: CashierLaunch, returned: @escaping @MainActor (CashierReturn) -> Void) -> Bool {
        launches.append(input.channel)
        callbacks.append(returned)
        return starts
    }

    func copyPaymentID(_ id: String) {
        copied.append(id)
    }

    func contactSupport() {
        contacts += 1
    }
}

actor CashierServer: CashierAPI {
    var calls: [ApiCall] = []
    var expectedOwners: [RequestOwnership?] = []
    private var replies: [ApiResult] = []
    private var waiting: CheckedContinuation<ApiResult, Never>?

    func reply(_ results: ApiResult...) {
        for result in results {
            if let waiting {
                self.waiting = nil
                waiting.resume(returning: result)
            } else {
                replies.append(result)
            }
        }
    }

    func send(_ call: ApiCall, isValid: @escaping @Sendable () -> Bool,
              sendAllowed: @escaping @Sendable () -> Bool, expected: RequestOwnership?) async -> ApiResult {
        guard isValid(), sendAllowed() else { return .localReject(reason: "blocked") }
        calls.append(call)
        expectedOwners.append(expected)
        guard replies.isEmpty else { return replies.removeFirst() }
        return await withCheckedContinuation { waiting = $0 }
    }
}

@MainActor
class CashierTestCase: XCTestCase {
    let seller = TestSeller()
    let server = CashierServer()
    let original = "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5b10"
    let other = "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5b11"

    func makeQuote() throws -> CashierQuote {
        try XCTUnwrap(CashierQuote(type: "sandbox", reference: "test-object", title: "Test", amountFen: 1,
                                   expires: seller.now.addingTimeInterval(600)))
    }

    func make() throws -> CashierController {
        try XCTUnwrap(CashierController(quote: makeQuote(), host: seller, api: server, sdk: seller))
    }

    func wait(_ condition: @escaping @MainActor () async -> Bool) async {
        let end = Date().addingTimeInterval(5)
        while await !condition() {
            if Date() > end {
                return XCTFail("异步回调未结束")
            }
            try? await Task.sleep(for: .milliseconds(4))
        }
    }

    func settle(_ controller: CashierController) async {
        await wait { controller.request == nil }
    }

    func response(_ object: [String: Any] = [:]) -> ApiResult {
        .success(data: try? JSONSerialization.data(withJSONObject: object), traceId: nil, idempotencyKey: nil)
    }

    func error(_ code: Int, details: [String: Any] = [:]) -> ApiResult {
        .failure(code: code, msg: "", data: try? JSONSerialization.data(withJSONObject: details), traceId: nil,
                 effect: ErrorEffect(code: code, kind: .disableButton, disableMillis: 40000), idempotencyKey: nil)
    }

    func object(_ channel: PayChannel = .wechatPay, _ status: PayOrderStatus = .pending,
                launch: Bool = false) -> [String: Any] {
        var data: [String: Any] = [
            "pay_order_id": channel == .wechatPay ? original : other, "pay_channel": channel.rawValue,
            "biz_type": "sandbox", "biz_ref": "test-object", "status": status.rawValue, "amount_fen": 1,
            "refunded_fen": 0, "created_at": "2027-01-15T08:00:00+00:00", "expire_at": "2027-01-15T08:15:00Z",
            "paid_at": NSNull(), "closed_at": NSNull(),
        ]
        if status == .paid {
            data["paid_at"] = "2027-01-15T08:02:00.413Z"
        }
        if status == .closed {
            data["closed_at"] = "2027-01-15T08:02:00Z"
        }
        if launch {
            var fields = ["order_str": "stub-only"]
            if channel == .wechatPay {
                let keys = ["appid", "partnerid", "prepayid", "package", "noncestr", "timestamp", "sign"]
                fields = Dictionary(uniqueKeysWithValues: keys.map { ($0, "stub-only") })
            }
            data["launch"] = fields
        }
        return data
    }

    func placed() async throws -> CashierController {
        let controller = try make()
        await server.reply(response(object(launch: true)))
        controller.confirm()
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .waitingForSDK)
        return controller
    }
}

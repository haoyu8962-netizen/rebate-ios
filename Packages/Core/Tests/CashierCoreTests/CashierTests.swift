@testable import CashierCore
import CouliNetwork
import Foundation
import Generated
import XCTest

final class CashierTests: CashierTestCase {
    func testDefaultClosedAndBothRequirementsMandatory() throws {
        let quote = try makeQuote()
        let flags = seller.availability
        seller.availability = CashierAvailability()
        XCTAssertNil(CashierController(quote: quote, host: seller, api: server, sdk: seller))
        seller.availability = CashierAvailability(enabled: true, registered: ["sandbox"], channels: [.alipay])
        XCTAssertNil(CashierController(quote: quote, host: seller, api: server, sdk: seller))
        seller.availability = CashierAvailability(enabled: true, offeredOnIOS: ["sandbox"], channels: [.wechatPay])
        XCTAssertNil(CashierController(quote: quote, host: seller, api: server, sdk: seller))
        seller.availability = flags
        seller.installed = []
        XCTAssertNil(CashierController(quote: quote, host: seller, api: server, sdk: seller))
        seller.installed = [.alipay]
        XCTAssertEqual(try make().state.channels, [.alipay])
        seller.owner = nil
        XCTAssertNil(CashierController(quote: quote, host: seller, api: server, sdk: seller))
    }

    func testOnceOnlyReturnThenConfirmedByGET() async throws {
        let controller = try await placed()
        let callback = try XCTUnwrap(seller.callbacks.first)
        await server.reply(response(), response(object()))
        callback(.needsConfirmation)
        callback(.cancelled)
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .confirming)
        controller.confirm()
        controller.choose(.alipay)
        XCTAssertEqual(seller.launches, [.wechatPay])
        await server.reply(response(object(.wechatPay, .paid)))
        controller.refresh()
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .paid)
        controller.confirm()
        controller.cancelOrder()
        controller.refresh()
        let calls = await server.calls
        XCTAssertEqual(calls.map(\.operationId), ["createPayOrder", "payOrderReturned", "getPayOrder", "getPayOrder"])
        let data = try XCTUnwrap(calls.first?.body?.data(using: .utf8))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: data) as? [String: String],
                       ["biz_type": "sandbox", "biz_ref": "test-object", "pay_channel": "wechat_pay"])
        XCTAssertFalse(calls[0].idempotencyKey?.isEmpty ?? true)
        XCTAssertTrue(calls.dropFirst().allSatisfy { $0.body == nil && $0.pathParams == ["pay_order_id": original] })
        let sentOwners = await server.expectedOwners
        XCTAssertTrue(sentOwners.allSatisfy { $0 == seller.owner && $0 != nil })
    }
}

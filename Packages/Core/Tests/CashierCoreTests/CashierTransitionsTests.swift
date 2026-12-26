@testable import CashierCore
import Foundation
import Generated
import XCTest

final class CashierTransitionsTests: CashierTestCase {
    private func retryable() async throws -> CashierController {
        let controller = try await placed()
        let callback = try XCTUnwrap(seller.callbacks.first)
        await server.reply(response(), response(object()))
        callback(.cancelled)
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .retryable)
        return controller
    }

    func testSwitchNeedsConfirmationAndKeepsOldRoundOutOfNewChannel() async throws {
        let controller = try await retryable()
        controller.choose(.alipay)
        XCTAssertEqual(controller.state.stage, .switching)
        controller.confirm()
        controller.keepChannel()
        XCTAssertEqual(controller.state.selection, .wechatPay)
        XCTAssertEqual(controller.state.stage, .retryable)
        controller.choose(.alipay)
        await server.reply(response(object(.alipay, launch: true)))
        controller.confirmSwitch()
        controller.confirmSwitch()
        await settle(controller)
        XCTAssertEqual(seller.launches, [.wechatPay, .alipay])
        let previous = try XCTUnwrap(seller.callbacks.first)
        previous(.needsConfirmation)
        XCTAssertEqual(controller.state.stage, .waitingForSDK)
        let selected = try XCTUnwrap(seller.callbacks.last)
        await server.reply(response(), response(object(.alipay, .paid)))
        selected(.cancelled)
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .paid)
        XCTAssertEqual(controller.state.order?.id, other)
        let calls = await server.calls
        XCTAssertEqual(calls.filter { $0.operationId == "payOrderReturned" }.count, 2)
        XCTAssertEqual(calls.filter { $0.operationId == "createPayOrder" }.count, 2)
        XCTAssertNotEqual(calls[0].idempotencyKey, calls[3].idempotencyKey)
        XCTAssertEqual(calls.last?.pathParams, ["pay_order_id": other])
    }

    func testOldOrderNotYetClosedAllowsOnlyLookup() async throws {
        let controller = try await retryable()
        controller.choose(.alipay)
        await server.reply(error(20902, details: ["resource": "pay_order"]))
        controller.confirmSwitch()
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .switchPending)
        controller.confirm()
        controller.cancelOrder()
        controller.choose(.alipay)
        controller.confirmSwitch()
        await server.reply(response(object()), response(object(.wechatPay, .paid)))
        controller.refresh()
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .switchPending)
        controller.refresh()
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .paid)
        XCTAssertEqual(seller.launches, [.wechatPay])
        let calls = await server.calls
        XCTAssertEqual(calls.count, 6)
        XCTAssertEqual(calls.suffix(2).map(\.operationId), ["getPayOrder", "getPayOrder"])
    }

    func testAlreadyPaidResponseMustBeConfirmedByStatus() async throws {
        let controller = try make()
        await server.reply(error(30902, details: ["pay_order_id": other]))
        controller.confirm()
        await wait { await self.server.calls.count == 2 }
        XCTAssertEqual(controller.state.stage, .checking)
        XCTAssertTrue(seller.launches.isEmpty)
        await server.reply(response(object(.alipay, .paid)))
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .paid)
        controller.copyID()
        XCTAssertEqual(seller.copied, [other])
    }

    func testCancelCanRevealPaidOrWaitUntilConfirmedClosed() async throws {
        let controller = try await retryable()
        await server.reply(response(object()))
        controller.cancelOrder()
        controller.cancelOrder()
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .cancelPending)
        controller.confirm()
        controller.cancelOrder()
        await server.reply(response(object(.wechatPay, .paid)))
        controller.refresh()
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .paid)
        XCTAssertFalse(controller.state.closedAfterCancellation)
        let calls = await server.calls
        XCTAssertEqual(calls.suffix(2).map(\.operationId), ["cancelPayOrder", "getPayOrder"])
        XCTAssertNil(calls.first { $0.operationId == "cancelPayOrder" }?.body)
    }

    func testConfirmedClosedCannotBePaidAgain() async throws {
        let controller = try await retryable()
        await server.reply(response(object(.wechatPay, .closed)))
        controller.cancelOrder()
        await settle(controller)
        XCTAssertTrue(controller.state.closedAfterCancellation)
        controller.confirm()
        controller.choose(.alipay)
        controller.confirmSwitch()
        XCTAssertEqual(controller.state.stage, .closed)
        XCTAssertEqual(seller.launches, [.wechatPay])
        controller.contactSupport()
        XCTAssertEqual(seller.contacts, 1)
    }

    func testFailedSDKStartChecksBeforeRetryWithoutReturned() async throws {
        seller.starts = false
        let controller = try make()
        await server.reply(response(object(launch: true)), response(object()))
        controller.confirm()
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .retryable)
        let calls = await server.calls
        XCTAssertEqual(calls.map(\.operationId), ["createPayOrder", "getPayOrder"])
    }

    func test429BlocksRapidRetriesEvenAfterServerReject() async throws {
        let controller = try make()
        await server.reply(error(42901))
        controller.confirm()
        await settle(controller)
        XCTAssertTrue(controller.gate.active)
        controller.choose(.alipay)
        controller.confirm()
        let calls = await server.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(controller.state.selection, .wechatPay)
        controller.gate.reset()
    }

    func testRetryAfterAmbiguityUsesSameKeyButConfirmedConflictChangesKey() async throws {
        let controller = try make()
        await server.reply(error(50401), error(20901), error(50306), response(object(launch: true)))
        for _ in 0..<4 {
            controller.confirm()
            controller.confirm()
            await settle(controller)
        }
        let calls = await server.calls
        XCTAssertEqual(calls.count, 4)
        XCTAssertEqual(calls[0].idempotencyKey, calls[1].idempotencyKey)
        XCTAssertNotEqual(calls[1].idempotencyKey, calls[2].idempotencyKey)
        XCTAssertNotEqual(calls[2].idempotencyKey, calls[3].idempotencyKey)
        XCTAssertEqual(seller.launches, [.wechatPay])
    }
}

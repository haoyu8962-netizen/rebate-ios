@testable import CashierCore
import Foundation
import Generated
import XCTest

final class CashierGuardTests: CashierTestCase {
    func testNoLaunchAfterGoingToBackgroundEvenIfForegroundBeforeResponse() async throws {
        let controller = try make()
        controller.confirm()
        await wait { await self.server.calls.count == 1 }
        controller.foreground(false)
        controller.foreground(true)
        await server.reply(response(object(launch: true)))
        await settle(controller)
        XCTAssertTrue(seller.launches.isEmpty)
        XCTAssertEqual(controller.state.stage, .confirming)
    }

    func testExpiredQuoteAndDisabledChannelAfterRequestPreventSDKCall() async throws {
        let first = try make()
        first.confirm()
        await wait { await self.server.calls.count == 1 }
        seller.now.addTimeInterval(605)
        await server.reply(response(object(launch: true)))
        await settle(first)
        XCTAssertTrue(seller.launches.isEmpty)
        seller.now.addTimeInterval(-605)
        let second = try make()
        second.confirm()
        await wait { await self.server.calls.count == 2 }
        seller.installed.remove(.wechatPay)
        await server.reply(response(object(launch: true)))
        await settle(second)
        XCTAssertTrue(seller.launches.isEmpty)
    }

    func testAccountChangeBeforeResponseRemovesAllPaymentDetails() async throws {
        let controller = try make()
        controller.confirm()
        await wait { await self.server.calls.count == 1 }
        seller.owner = nil
        await server.reply(response(object(launch: true)))
        await settle(controller)
        XCTAssertNil(controller.state.order)
        XCTAssertEqual(controller.state.stage, .disabled)
        XCTAssertTrue(seller.launches.isEmpty)
        controller.copyID()
        controller.contactSupport()
        XCTAssertTrue(seller.copied.isEmpty)
        XCTAssertEqual(seller.contacts, 0)
    }

    func testLateReturnAfterAccountSwitchDoesNotQueryOrExposeOrder() async throws {
        let controller = try await placed()
        seller.owner = nil
        try XCTUnwrap(seller.callbacks.first)(.needsConfirmation)
        await settle(controller)
        XCTAssertNil(controller.state.order)
        let calls = await server.calls
        XCTAssertEqual(calls.count, 1)
    }

    func testBackgroundCallbackWaitsForForegroundAndFiresOnce() async throws {
        let controller = try await placed()
        let callback = try XCTUnwrap(seller.callbacks.first)
        controller.foreground(false)
        callback(.needsConfirmation)
        callback(.cancelled)
        let callsBefore = await server.calls
        XCTAssertEqual(callsBefore.count, 1)
        await server.reply(response(), response(object(.wechatPay, .paid)))
        controller.foreground(true)
        callback(.cancelled)
        await settle(controller)
        let callsAfter = await server.calls
        XCTAssertEqual(callsAfter.map(\.operationId), ["createPayOrder", "payOrderReturned", "getPayOrder"])
        XCTAssertEqual(controller.state.stage, .paid)
    }

    func testMissingOrStaleSDKResponseHasNoAuthorityToMarkPaid() async throws {
        let controller = try await placed()
        await server.reply(response(object(.wechatPay, .paid)), error(50401))
        controller.checkAfterReturn()
        try XCTUnwrap(seller.callbacks.first)(.needsConfirmation)
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .confirming)
        XCTAssertTrue(controller.state.lookupFailed)
        controller.confirm()
        let calls = await server.calls
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(seller.launches, [.wechatPay])
    }

    func testDifferentOrderCannotReplacePendingEvenIfPaid() async throws {
        let controller = try await placed()
        await server.reply(response(), response(object(.alipay, .paid)))
        try XCTUnwrap(seller.callbacks.first)(.needsConfirmation)
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .stale)
        XCTAssertEqual(controller.state.order?.id, original)
        XCTAssertEqual(controller.state.order?.status, .pending)
    }

    func testClosedServiceAndForeignOrderStopFlow() async throws {
        let denied = try make()
        await server.reply(error(30901))
        denied.confirm()
        await settle(denied)
        XCTAssertEqual(denied.state.stage, .disabled)
        let foreign = try make()
        await server.reply(error(30902, details: ["pay_order_id": original]), error(30701))
        foreign.confirm()
        await settle(foreign)
        XCTAssertEqual(foreign.state.stage, .disabled)
        XCTAssertNil(foreign.state.order)
        XCTAssertTrue(seller.launches.isEmpty)
    }

    func testMalformedPriceIDOrProductNeverStartsPayment() async throws {
        let invalid: [(String, Any)] = [
            ("amount_fen", 2), ("amount_fen", true), ("amount_fen", 1.5), ("amount_fen", "1"),
            ("refunded_fen", -1), ("refunded_fen", 2), ("biz_ref", "different"), ("biz_type", "different"),
            ("pay_order_id", "../other"), ("pay_channel", "unsupported"), ("status", "PAID"),
            ("status", "PENDING_OTHER"), ("expire_at", "yesterday"), ("created_at", "2037-01-01T00:00:00Z"),
        ]
        let quote = try makeQuote()
        for (key, value) in invalid {
            var row = object(launch: true)
            row[key] = value
            XCTAssertNil(CashierOrder(row, quote: quote), key)
        }
        let controller = try make()
        var row = object(launch: true)
        row["amount_fen"] = 999
        await server.reply(response(row))
        controller.confirm()
        await settle(controller)
        XCTAssertEqual(controller.state.stage, .stale)
        XCTAssertTrue(seller.launches.isEmpty)
    }

    func testLaunchOnlyUsesExpectedBranchAndNoDiagnosticContents() throws {
        let pay = try XCTUnwrap(CashierLaunch(channel: .alipay, object: ["order_str": "stub-only"]))
        XCTAssertFalse(String(describing: pay).contains("stub-only"))
        XCTAssertFalse(String(reflecting: pay).contains("stub-only"))
        XCTAssertTrue(Mirror(reflecting: pay).children.isEmpty)
        XCTAssertNil(CashierLaunch(channel: .wechatPay, object: ["order_str": "stub-only"]))
        XCTAssertNil(CashierLaunch(channel: .alipay, object: ["order_str": "stub-only", "url": "extra"]))
        XCTAssertNil(CashierLaunch(channel: .alipay, object: ["order_str": " "]))
        XCTAssertNil(CashierLaunch(channel: .unknown, object: ["order_str": "stub-only"]))
    }
}

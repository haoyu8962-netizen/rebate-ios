import CouliNetwork
import Foundation
@testable import Trade
import TradeJump
import XCTest

@MainActor
final class PageAuthorizationTests: XCTestCase {
    private let api = FakeTradeApi()
    private let webCode = FakeWebCode()
    private let ports = FakePorts()

    private func make(_ valid: @escaping @MainActor () -> Bool = { true }) -> AuthManageController {
        AuthManageController(
            api: api, executor: TradeJumpExecutor(ports: ports, baichuan: UnavailableBaichuan(), sink: FakeSink()),
            ports: ports, webCode: webCode, baichuan: UnavailableBaichuan(), stillOwned: valid
        )
    }

    private func status(_ status: String, on platform: String = "taobao") -> ApiResult {
        TradeFixtures.ok(["items": [["platform": platform, "status": status]]])
    }

    private func start(_ controller: AuthManageController, _ platform: String = "taobao")
        -> Task<PageAuthorizationResult, Never> {
        Task { await controller.authorizeFromPage(platform) }
    }

    private func respond(_ index: Int, _ response: ApiResult) async {
        await eventually { self.api.calls.count > index }
        api.reply(index, response)
    }

    func testActiveBlockedAndUnknownStatusNeverLaunch() async {
        for (index, expected) in [PageAuthorizationResult.binding(.active), .binding(.blocked), .failed].enumerated() {
            let task = start(make())
            await respond(index, status(["active", "blocked", "other"][index]))
            let value = await task.value
            XCTAssertEqual(value, expected)
        }
        XCTAssertTrue(api.calls(TradeOperations.getUnionAuthUrl).isEmpty)
        XCTAssertEqual(webCode.calls, 0)
    }

    func testMissingOrDuplicateRowAndUnsupportedPlatform() async {
        let unsupported = await make().authorizeFromPage("jd")
        XCTAssertEqual(unsupported, .failed)
        XCTAssertTrue(api.calls.isEmpty)
        let row = ["platform": "taobao", "status": "invalid"]
        for (index, rows) in [[["platform": "pdd", "status": "active"]], [row, row]].enumerated() {
            let task = start(make())
            await respond(index, TradeFixtures.ok(["items": rows]))
            let value = await task.value
            XCTAssertEqual(value, .failed)
        }
        XCTAssertTrue(api.calls(TradeOperations.getUnionAuthUrl).isEmpty)
    }

    func testTaobaoWaitsForReadbackAndNeverReplaysPurchase() async {
        let task = start(make())
        await respond(0, status("unbound"))
        await respond(1, TradeFixtures.ok(["auth_url": "https://o.test", "state": "s", "auth_methods": ["web_code"]]))
        await respond(2, TradeFixtures.ok(["status": "active"]))
        await respond(3, status("pending_auth"))
        let value = await task.value
        XCTAssertEqual(value, .binding(.pendingAuth))
        XCTAssertEqual(webCode.calls, 1)
        XCTAssertEqual(api.calls.map(\.operationId), [
            TradeOperations.listUnionBindings, TradeOperations.getUnionAuthUrl,
            TradeOperations.bindUnion, TradeOperations.listUnionBindings,
        ])
    }

    func testPddRefreshOnReturnOnly() async {
        let controller = make()
        ports.launchResults = [true]
        let task = start(controller, "pdd")
        await respond(0, status("invalid", on: "pdd"))
        let jump: TradeObject = [
            "primary": ["type": "universal_link", "value": "https://auth.test/p"], "fallbacks": [],
            "expire_at": TradeFixtures.future(),
        ]
        await respond(1, TradeFixtures.ok(["auth_jump": jump]))
        await eventually { self.ports.launched.count == 1 }
        controller.onBackground()
        XCTAssertEqual(api.calls.count, 2)
        controller.onForeground()
        await respond(2, status("active", on: "pdd"))
        let value = await task.value
        XCTAssertEqual(value, .binding(.active))
        XCTAssertEqual(api.calls.count, 3)
        XCTAssertEqual(ports.launched.count, 1)
    }

    func testLostPageAndSessionOrForegroundCannotAuthorize() async {
        var current = true
        let controller = make { current }
        let task = start(controller)
        await eventually { self.api.calls.count == 1 }
        current = false
        controller.sessionChanged()
        let value = await task.value
        XCTAssertEqual(value, .failed)
        XCTAssertTrue(controller.revoked)
        let next = make()
        let second = start(next)
        await eventually { self.api.calls.count == 2 }
        next.onBackground()
        next.onForeground()
        api.reply(1, status("unbound"))
        let after = await second.value
        XCTAssertEqual(after, .cancelled)
        XCTAssertTrue(api.calls(TradeOperations.getUnionAuthUrl).isEmpty)
    }

    func testCancellingTaskSettlesOnceAndRevokesPendingRequest() async {
        let controller = make()
        let task = start(controller)
        await eventually { self.api.calls.count == 1 }
        task.cancel()
        let value = await task.value
        XCTAssertEqual(value, .cancelled)
        XCTAssertFalse(api.isValid(0))
        controller.leave()
        controller.sessionChanged()
        let another = await controller.authorizeFromPage("taobao")
        XCTAssertEqual(another, .failed)
        XCTAssertEqual(api.calls.count, 1)
    }

    func testUserCancelAndServiceFailureHaveDifferentOutcomes() async {
        webCode.result = .cancelled
        let task = start(make())
        await respond(0, status("released"))
        await respond(1, TradeFixtures.ok(["auth_url": "https://o.test", "state": "s", "auth_methods": ["web_code"]]))
        let value = await task.value
        XCTAssertEqual(value, .cancelled)
        let second = start(make())
        await respond(2, TradeFixtures.fail(50001))
        let failed = await second.value
        XCTAssertEqual(failed, .failed)
        let third = start(make())
        await respond(3, status("invalid"))
        await respond(4, TradeFixtures.fail(30153))
        let blocked = await third.value
        XCTAssertEqual(blocked, .binding(.blocked))
        XCTAssertTrue(api.calls(TradeOperations.bindUnion).isEmpty)
    }
}

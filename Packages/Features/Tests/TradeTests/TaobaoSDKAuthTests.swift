import CouliNetwork
import Foundation
@testable import Trade
import TradeJump
import XCTest

/// APP-23 / CT-28。每个 state 配一把服务端指定的公开标识，SDK 不取默认应用，不复用上一轮凭证。
@MainActor
final class TaobaoSDKAuthTests: XCTestCase {
    private final class SDK: BaichuanAdapter {
        var ready = true
        var supportsSdkToken: Bool {
            ready
        }

        var keys: [String] = []
        var answer = BaichuanAuthResult.token(accessToken: "fixture-only", expiresIn: 3600)
        var suspend = false
        var waiting: CheckedContinuation<BaichuanAuthResult, Never>?

        func initialize() -> Bool {
            ready
        }

        func retryInitIfFailed() -> Bool {
            ready
        }

        func open(_: String) -> BaichuanOpenResult {
            .failed
        }

        func authorize(appKey: String) async -> BaichuanAuthResult {
            keys.append(appKey)
            if suspend {
                return await withCheckedContinuation { waiting = $0 }
            }
            return answer
        }

        func finish() {
            waiting?.resume(returning: answer)
            waiting = nil
        }
    }

    private let sdk = SDK()
    private let api = FakeTradeApi()
    private let web = FakeWebCode()
    private let owner = RequestOwnership(account: "test", generation: 2, epoch: 3)
    private var active = true
    private var permitted = true
    private var retriable = true
    private var key = 0
    private var context: TradeObject {
        [
            "state": "first", "sdk_app_key": "demo-union-key", "auth_url": "https://example.invalid/oauth",
            "auth_methods": ["sdk_token", "web_code"],
        ]
    }

    private func flow() -> TaobaoAuthFlow {
        TaobaoAuthFlow(
            calls: TradeCalls(api: api), group: "test", webCode: web, baichuan: sdk,
            keyGenerator: { self.key += 1; return "attempt-\(self.key)" }, expected: owner,
            alive: { self.active }, installed: { _ in "yes" }, launchAllowed: { self.permitted },
            relaunchAllowed: { self.retriable }
        )
    }

    func testMethodSelectionRespectsServerOrderAndNeverUsesAnImplicitApp() {
        let auth = flow()
        var data = context
        for key: Any? in [nil, "", " ", "bad\nkey", 23, NSNull()] {
            data["sdk_app_key"] = key
            XCTAssertEqual(auth.pick(platform: "taobao", data: data), "web_code")
            XCTAssertNil(auth.pick(platform: "taobao", data: data, excluded: ["web_code"]))
        }
        data = context
        XCTAssertEqual(auth.pick(platform: "taobao", data: data), "sdk_token")
        XCTAssertNil(auth.pick(platform: "jd", data: data))
        data["auth_methods"] = ["web_code", "sdk_token"]
        XCTAssertEqual(auth.pick(platform: "taobao", data: data), "web_code")
        data["auth_url"] = nil
        XCTAssertEqual(auth.pick(platform: "taobao", data: data), "sdk_token")
        data["state"] = " "
        XCTAssertNil(auth.pick(platform: "taobao", data: data))
        sdk.ready = false
        XCTAssertEqual(auth.pick(platform: "taobao", data: context), "web_code")
        XCTAssertTrue(sdk.keys.isEmpty)
        XCTAssertTrue(api.calls.isEmpty)
    }

    func testServerAppKeyNeverBecomesABindingField() async throws {
        let auth = flow()
        api.auto = { _ in TradeFixtures.ok(["status": "active"]) }
        guard case .bound = await auth.run(platform: "taobao", initial: context) else { return XCTFail("bind") }
        XCTAssertEqual(sdk.keys, ["demo-union-key"])
        XCTAssertEqual(web.calls, 0)
        XCTAssertEqual(api.calls.count, 1)
        let call = try XCTUnwrap(api.calls.first)
        XCTAssertEqual(call.operationId, TradeOperations.bindUnion)
        XCTAssertEqual(api.expected(call.operationId), [owner])
        let body = TradeFixtures.body(call)
        XCTAssertEqual(Set(body.keys), ["auth_method", "state", "access_token", "expires_in"])
        XCTAssertEqual(body["auth_method"] as? String, "sdk_token")
        XCTAssertEqual(body["state"] as? String, "first")
        XCTAssertEqual(body["expires_in"] as? Int, 3600)
        XCTAssertEqual(body["access_token"] as? String, "fixture-only")
    }

    func testRetryAcquiresANewStateKeyAndIdempotencyAsAPair() async throws {
        let auth = flow()
        let run = Task { await auth.run(platform: "taobao", initial: context) }
        await eventually { self.api.pendingCount() == 1 }
        api.reply(0, TradeFixtures.fail(30104))
        await eventually { self.api.calls.count == 2 }
        var next = context
        next["state"] = "second"
        next["sdk_app_key"] = "second-key"
        sdk.answer = .token(accessToken: "second-fixture", expiresIn: 125)
        api.reply(1, TradeFixtures.ok(next))
        await eventually { self.api.calls.count == 3 }
        api.reply(2, TradeFixtures.ok(["status": "active"]))
        guard case .bound = await run.value else { return XCTFail("renew") }
        let calls = api.calls(TradeOperations.bindUnion)
        XCTAssertEqual(sdk.keys, ["demo-union-key", "second-key"])
        XCTAssertEqual(calls.count, 2)
        XCTAssertNotEqual(calls.first?.idempotencyKey, calls.last?.idempotencyKey)
        let body = try TradeFixtures.body(XCTUnwrap(calls.last))
        XCTAssertEqual(body["state"] as? String, "second")
        XCTAssertEqual(body["expires_in"] as? Int, 125)
        XCTAssertEqual(body["access_token"] as? String, "second-fixture")
    }

    func testBadCredentialsAndCancelledConsentNeverBindOrAutomaticallyLaunchWeb() async {
        let auth = flow()
        api.auto = { _ in TradeFixtures.ok(["status": "active"]) }
        for answer in [BaichuanAuthResult.token(accessToken: "", expiresIn: 1),
                       .token(accessToken: "fixture", expiresIn: 0),
                       .token(accessToken: String(repeating: "x", count: 4097), expiresIn: 10), .failed] {
            sdk.answer = answer
            guard case .failed = await auth.run(platform: "taobao", initial: context) else { return XCTFail("fail") }
        }
        sdk.answer = .cancelled
        guard case .cancelled = await auth.run(platform: "taobao", initial: context) else { return XCTFail("cancel") }
        XCTAssertEqual(web.calls, 0)
        XCTAssertTrue(api.calls.isEmpty)
    }

    func testRevokedLaunchAndLateSuccessAfterLeavingAreIgnored() async {
        let auth = flow()
        permitted = false
        guard case .launchBlocked = await auth.run(platform: "taobao", initial: context) else {
            return XCTFail("launch")
        }
        XCTAssertTrue(sdk.keys.isEmpty)
        permitted = true
        sdk.suspend = true
        let run = Task { await auth.run(platform: "taobao", initial: context) }
        await eventually { self.sdk.waiting != nil }
        XCTAssertTrue(auth.sessionOpen)
        auth.cancelSession()
        XCTAssertFalse(auth.sessionOpen)
        sdk.finish()
        guard case .cancelled = await run.value else { return XCTFail("late") }
        XCTAssertTrue(api.calls.isEmpty)
    }

    func testRejectedSDKIsNotReusedWhenServerStillOffersIt() async throws {
        let auth = flow()
        let run = Task { await auth.run(platform: "taobao", initial: context) }
        await eventually { self.api.pendingCount() == 1 }
        api.reply(0, TradeFixtures.fail(30104, ["reason": "credential_invalid"]))
        await eventually { self.api.calls.count == 2 }
        var refreshed = context
        refreshed["state"] = "web-state"
        api.reply(1, TradeFixtures.ok(refreshed))
        await eventually { self.api.calls.count == 3 }
        api.reply(2, TradeFixtures.ok(["status": "active"]))
        guard case .bound = await run.value else { return XCTFail("fallback") }
        XCTAssertEqual(sdk.keys, ["demo-union-key"])
        XCTAssertEqual(web.calls, 1)
        let body = try TradeFixtures.body(XCTUnwrap(api.calls.last))
        XCTAssertEqual(Set(body.keys), ["state", "auth_method", "code"])
        XCTAssertEqual(body["state"] as? String, "web-state")
        XCTAssertEqual(body["auth_method"] as? String, "web_code")
    }

    func testChangedOwnerWhileInTaobaoDoesNotSendCredential() async {
        let auth = flow()
        sdk.suspend = true
        let run = Task { await auth.run(platform: "taobao", initial: context) }
        await eventually { self.sdk.waiting != nil }
        active = false
        sdk.finish()
        guard case .abandoned = await run.value else { return XCTFail("stale") }
        XCTAssertTrue(api.calls.isEmpty)
    }
}

import BridgeHost
@testable import Couli
import Foundation
import Router
import Trade
import Update
import XCTest

/// 03 §4.4、§4.5。网页授权已在后台完成，版本复查开始前本页内存待办已失效。桥必须自行结算。
extension BridgeDisabledMethodsWebTests {
    private struct ExpiryFlow {
        let app: MeAppFixture
        let web: AppWeb
        let trade: AppTrade
        let checker: StubUpdateChecker
        let host: BridgeHost
    }

    private func prepareExpiryFlow() async throws -> (ExpiryFlow, DisabledMethodsFixture) {
        script.ok("GET /v1/config", #"{"kf":{},"features":{"platform_status":{"pdd":"on"}}}"#)
        script.on("GET /v1/unions/bindings", .hold)
        // 无有效 scheme，且在授权同一轮主线程中退到后台，不向系统提交外跳。
        let plan = """
        {"auth_jump":{"primary":{"type":"scheme","value":"fixture-without-a-scheme"},
        "fallbacks":[],"expire_at":"2099-01-01T00:00:00Z"}}
        """
        script.fail("POST /v1/links/convert", 30111, data: plan)
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let app = make(update: checker)
        await app.loadConfig()
        let web = makeWeb(app)
        let trade = AppTrade(
            network: app.network, config: app.config, privacy: app.routing.privacy, routing: app.routing,
            login: app.login, credentialsReadable: { true }, track: { _, _ in }
        )
        trade.overrides.mark("pdd", status: "on")
        web.trade = trade
        let fixture = try DisabledMethodsFixture(client: app.client, disabled: [])
        let host = try pageHost(app, web, fixture)
        return (ExpiryFlow(app: app, web: web, trade: trade, checker: checker, host: host), fixture)
    }

    private func approveWebWhileBackgrounded(_ flow: ExpiryFlow) async throws -> OpenPurchaseController {
        await waitUntil("未出现拼多多授权弹层") {
            flow.web.pageTrade.active?.controller.state.dialog == .authSheet(platform: "pdd", busy: false)
        }
        let controller = try XCTUnwrap(flow.web.pageTrade.active?.controller)
        let routing = flow.app.routing
        controller.authorize(try XCTUnwrap(controller.state.dialogTicket))
        flow.trade.sceneChanged(active: false)
        routing.sceneEnteredBackground()
        await waitUntil("授权未进入回流等待") { controller.state.dialog == nil }
        routing.sceneBecameActive()
        flow.trade.sceneChanged(active: true)
        await waitUntil("未挂起本次授权确认") {
            self.requests("GET", "/v1/unions/bindings").contains { WalletStubProtocol.heldIds.contains($0.id) }
        }
        let query = try XCTUnwrap(requests("GET", "/v1/unions/bindings").first)
        flow.trade.sceneChanged(active: false)
        routing.sceneEnteredBackground()
        WalletStubProtocol.release(query.id, with: .envelope(
            code: 0, data: #"{"items":[{"platform":"pdd","status":"active"}]}"#, headers: [:]
        ))
        await waitUntil("后台未完成服务端确认") { controller.pendingAuthCode == nil }
        XCTAssertTrue(controller.isPageConversion)
        XCTAssertTrue(controller.transactionBusy)
        XCTAssertEqual(flow.host.inFlightCount, 1)
        XCTAssertEqual(flow.checker.calls, 1)
        XCTAssertEqual(requests("POST", "/v1/links/convert").count, 1)
        return controller
    }

    private func removePendingAndRecheck(_ flow: ExpiryFlow, keepNative: Bool) async throws {
        let controller = try await approveWebWhileBackgrounded(flow)
        let app = flow.app
        let backend = UserDefaultsPendingBackend()
        XCTAssertNil(backend.read())
        XCTAssertEqual(app.routing.webPurchases.allObjects.count, 1)
        let slot = try XCTUnwrap(app.routing.webPurchases.allObjects.first)
        XCTAssertEqual(slot.peek()?["kind"] as? String, PurchasePendingKeys.kindAuth)
        // 真实 TTL 边界由 AuthorizationPendingExpiryTests 拨动时钟。此处复现记录已被清除、没有计时来源的调用。
        slot.clear()
        XCTAssertNil(slot.peek())
        if keepNative {
            XCTAssertTrue(app.router.registerAction(PurchasePendingKeys.action, params: [
                "kind": PurchasePendingKeys.kindAuth, "platform": "taobao", "link_id": "other",
                "product_key": "tb:tea", PurchasePendingKeys.owner: UUID().uuidString,
                PurchasePendingKeys.attempt: "2",
            ]))
            XCTAssertNotNil(backend.read())
        }
        let expected = backend.read()
        let interval = Int64(UpdateGate.defaultRecheckIntervalSec + 1) * 1000
        app.update.gate.apply(result: UpdateFixtures.ok, now: app.update.clock() - interval)
        flow.checker.outcome = nil
        app.routing.sceneBecameActive()
        flow.trade.sceneChanged(active: true)
        XCTAssertEqual(flow.checker.calls, 2)
        XCTAssertEqual(app.routing.guardState.update, .checking)
        if !keepNative {
            XCTAssertNil(app.routing.scheduledLaunchRetryAt, "没有待办时不会再收到五秒截止通知")
        }
        XCTAssertFalse(controller.transactionBusy)
        // AppTrade 保留网页登记直到 convertAndOpen 的异步 defer 完成。全局入口紧随这次桥结算释放。
        await waitUntil("桥应在版本仍挂起时结束旧调用", timeout: 1) { flow.host.inFlightCount == 0 }
        XCTAssertFalse(flow.trade.transactionBusy)
        XCTAssertNil(flow.web.pageTrade.active)
        XCTAssertNotNil(app.update.checkStartedAt)
        XCTAssertEqual(app.routing.guardState.update, .checking)
        XCTAssertEqual(backend.read(), expected)
        flow.checker.deliver(.success(UpdateFixtures.ok))
        controller.loginPurchaseUpdateChanged()
        flow.trade.sceneChanged(active: false)
        flow.trade.sceneChanged(active: true)
        await settle()
        XCTAssertEqual(app.routing.guardState.update, .ok)
        XCTAssertEqual(backend.read(), expected)
        XCTAssertNil(flow.web.pageTrade.active)
        XCTAssertFalse(flow.trade.transactionBusy)
        XCTAssertEqual(flow.host.inFlightCount, 0)
    }

    private func checkWebApprovalLoss(keepNative: Bool) async throws {
        let backend = UserDefaultsPendingBackend()
        let original = backend.read()
        backend.delete()
        defer {
            if let original {
                backend.write(original)
            } else {
                backend.delete()
            }
        }
        let (flow, fixture) = try await prepareExpiryFlow()
        defer { flow.host.invalidate() }
        let source = try XCTUnwrap(flow.app.router.path.last?.id)
        let params = ["platform": "pdd", "product_key": "pdd:milk", "spm": "trusted"]
        let reply = try await fixture.call(flow.host, method: "trade.convertAndOpen", params: params) {
            try await self.removePendingAndRecheck(flow, keepNative: keepNative)
        }
        XCTAssertEqual(reply["code"] as? Int, BridgeCode.nativeError)
        XCTAssertEqual(flow.app.router.path.last?.id, source)
        XCTAssertEqual(requests("GET", "/v1/unions/bindings").count, 1)
        XCTAssertEqual(requests("POST", "/v1/links/convert").count, 1)
    }

    func testMissingWebAuthorizationEndsBridgeWhileNoVersionRetryIsScheduled() async throws {
        try await checkWebApprovalLoss(keepNative: false)
    }

    func testMissingWebAuthorizationCannotConsumeAnotherNativePurchase() async throws {
        try await checkWebApprovalLoss(keepNative: true)
    }
}

import BridgeHost
@testable import Couli
import Foundation
import Router
import Trade
import Update
import XCTest

/// 03 §4.4。H5 转链的授权待办只在本页内存中，也要收到本轮检查的五秒截止结论。
extension BridgeDisabledMethodsWebTests {
    private enum BindingArrival {
        case background
        case checking
    }

    private struct WebPurchase {
        let app: MeAppFixture
        let checker: StubUpdateChecker
        let web: AppWeb
        let trade: AppTrade
        let host: BridgeHost
    }

    private var webConvertPath: String {
        "/v1/links/convert"
    }

    private var webBindingsPath: String {
        "/v1/unions/bindings"
    }

    private func stubWebPurchase() {
        script.ok("GET /v1/config", #"{"kf":{},"features":{"platform_status":{"pdd":"on"}}}"#)
        script.on("GET " + webBindingsPath, .hold)
        script.ok("GET /v1/me/tips", #"{"jump_tip":{"pdd":"2026-10-01T12:00:00Z"}}"#)
        // 两份方案都没有可用的 scheme。授权在同一个主线程回合进后台，二次转链只验证响应与释放。
        let authorization = """
        {"auth_jump":{"primary":{"type":"scheme","value":"sample-without-a-scheme"},
        "fallbacks":[],"expire_at":"2099-01-01T00:00:00Z"}}
        """
        let converted = """
        {"attempt_id":"a","link_id":"from_server","price_changed":false,"availability":"ok",
        "old_final_price_fen":5410,"new_final_price_fen":5410,"new_rebate_min_fen":120,"new_rebate_max_fen":230,
        "jump":{"primary":{"type":"scheme","value":""},"fallbacks":[],"expire_at":"2099-01-01T00:00:00Z"}}
        """
        script.on("POST " + webConvertPath, .envelope(code: 30111, data: authorization, headers: [:]),
                  .envelope(code: 0, data: converted, headers: [:]))
    }

    private func assertPageOnly(_ flow: WebPurchase) {
        XCTAssertNil(UserDefaultsPendingBackend().read(), "H5 交易不能写入全局待办")
        XCTAssertNil(flow.app.router.pendingAction(PurchasePendingKeys.action))
        XCTAssertFalse(flow.app.router.hasPendingLaunchIntent)
    }

    private func holdWebBinding(_ flow: WebPurchase) async throws -> (OpenPurchaseController, Int) {
        await waitUntil("未显示本次 H5 转链的拼多多授权框") {
            flow.web.pageTrade.active?.controller.state.dialog == .authSheet(platform: "pdd", busy: false)
        }
        let purchase = try XCTUnwrap(flow.web.pageTrade.active?.controller)
        XCTAssertTrue(purchase.isPageConversion)
        XCTAssertEqual(purchase.pendingAuthCode, 30111)
        assertPageOnly(flow)
        purchase.authorize(try XCTUnwrap(purchase.state.dialogTicket))
        flow.trade.sceneChanged(active: false)
        flow.app.routing.sceneEnteredBackground()
        await waitUntil("授权未进入等待回流状态") { purchase.state.dialog == nil }
        XCTAssertTrue(requests("GET", webBindingsPath).isEmpty)
        flow.app.routing.sceneBecameActive()
        flow.trade.sceneChanged(active: true)
        await waitUntil("未收到授权状态复查请求") {
            self.requests("GET", self.webBindingsPath).contains { WalletStubProtocol.heldIds.contains($0.id) }
        }
        let query = try XCTUnwrap(requests("GET", webBindingsPath).first)
        XCTAssertTrue(WalletStubProtocol.heldIds.contains(query.id))
        XCTAssertEqual(flow.checker.calls, 1)
        XCTAssertEqual(flow.app.routing.guardState.update, .ok)
        XCTAssertEqual(requests("POST", webConvertPath).count, 1)
        assertPageOnly(flow)
        return (purchase, query.id)
    }

    private func completeWebBinding(_ id: Int, purchase: OpenPurchaseController) async {
        WalletStubProtocol.release(id, with: .envelope(
            code: 0, data: #"{"items":[{"platform":"pdd","status":"active"}]}"#, headers: [:]
        ))
        await waitUntil("授权状态已返回，执行器仍未处理") { purchase.pendingAuthCode == nil }
        XCTAssertTrue(purchase.transactionBusy, "授权已确认，原转链仍须等页面和版本许可")
        XCTAssertEqual(requests("POST", webConvertPath).count, 1)
    }

    private func beginWebRecheck(_ flow: WebPurchase, arrival: BindingArrival) async throws -> Int64 {
        let (purchase, query) = try await holdWebBinding(flow)
        let app = flow.app
        flow.trade.sceneChanged(active: false)
        app.routing.sceneEnteredBackground()
        if arrival == .background {
            await completeWebBinding(query, purchase: purchase)
        }
        let interval = Int64(UpdateGate.defaultRecheckIntervalSec + 1) * 1000
        app.update.gate.apply(result: UpdateFixtures.ok, now: app.update.clock() - interval)
        flow.checker.outcome = nil
        app.routing.sceneBecameActive()
        flow.trade.sceneChanged(active: true)
        let started = try XCTUnwrap(app.update.checkStartedAt)
        let opened = try XCTUnwrap(app.router.launchGatesOpenedAt)
        XCTAssertEqual(flow.checker.calls, 2)
        XCTAssertEqual(app.routing.guardState.update, .checking)
        if arrival == .checking {
            await completeWebBinding(query, purchase: purchase)
        }
        await settle()
        XCTAssertEqual(flow.host.inFlightCount, 1)
        XCTAssertTrue(flow.trade.transactionBusy)
        XCTAssertTrue(flow.web.pageTrade.active?.controller === purchase)
        XCTAssertEqual(requests("POST", webConvertPath).count, 1)
        assertPageOnly(flow)
        return max(started, opened) + 5000
    }

    private func finishWebRecheck(_ flow: WebPurchase, deadline: Int64, late: Bool) async {
        let routing = flow.app.routing
        if late {
            // 不发送新的前台或路由通知。只等桥自己结束，避免额外协调替代了应有的五秒计时。
            await waitUntil("内存授权待办超时后桥调用仍未结束", timeout: 7) { flow.host.inFlightCount == 0 }
            let ended = PendingActionStore.wallClockMillis()
            XCTAssertGreaterThanOrEqual(ended, deadline)
            XCTAssertLessThan(ended, deadline + 1500)
            XCTAssertNotNil(flow.app.update.checkStartedAt)
            XCTAssertEqual(routing.guardState.update, .unknown)
            XCTAssertNil(flow.web.pageTrade.active)
            XCTAssertFalse(flow.trade.transactionBusy)
        } else {
            XCTAssertLessThan(PendingActionStore.wallClockMillis(), deadline)
            XCTAssertEqual(routing.guardState.update, .checking)
            XCTAssertEqual(flow.host.inFlightCount, 1)
        }
        assertPageOnly(flow)
        XCTAssertEqual(requests("POST", webConvertPath).count, 1)
        flow.checker.deliver(.success(UpdateFixtures.ok))
        XCTAssertEqual(routing.guardState.update, .ok)
    }

    private func verifyWebPurchase(arrival: BindingArrival, late: Bool) async throws {
        let backend = UserDefaultsPendingBackend()
        let prior = backend.read()
        backend.delete()
        defer {
            if let prior {
                backend.write(prior)
            } else {
                backend.delete()
            }
        }
        stubWebPurchase()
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
        let bridge = try DisabledMethodsFixture(client: app.network.client, disabled: [])
        let host = try pageHost(app, web, bridge)
        defer { host.invalidate() }
        let flow = WebPurchase(app: app, checker: checker, web: web, trade: trade, host: host)
        let source = try XCTUnwrap(app.router.path.last?.id)
        let params = ["platform": "pdd", "product_key": "pdd:milk", "spm": "trusted"]
        let reply = try await bridge.call(host, method: "trade.convertAndOpen", params: params) {
            let deadline = try await self.beginWebRecheck(flow, arrival: arrival)
            await self.finishWebRecheck(flow, deadline: deadline, late: late)
        }
        XCTAssertEqual(reply["code"] as? Int, late ? 90500 : 0)
        XCTAssertEqual(app.router.path.last?.id, source)
        try await verifyWebCompletion(flow, reply: reply, late: late)
    }

    private func verifyWebCompletion(_ flow: WebPurchase, reply: [String: Any], late: Bool) async throws {
        XCTAssertNil(flow.web.pageTrade.active)
        XCTAssertFalse(flow.trade.transactionBusy)
        flow.trade.sceneChanged(active: false)
        flow.trade.sceneChanged(active: true)
        await quietWindow(0.2)
        assertPageOnly(flow)
        XCTAssertEqual(flow.host.inFlightCount, 0)
        XCTAssertEqual(requests("GET", webBindingsPath).count, 1)
        let sent = requests("POST", webConvertPath)
        XCTAssertEqual(sent.count, late ? 1 : 2, "迟到成功不能补发，期限内成功只能继续一次")
        let first = try XCTUnwrap(sent.first)
        XCTAssertEqual(first.json["scene"] as? String, "h5")
        guard !late else { return }
        let second = try XCTUnwrap(sent.last)
        XCTAssertEqual(first.body, second.body)
        XCTAssertNotEqual(try XCTUnwrap(first.header("Idempotency-Key")),
                          try XCTUnwrap(second.header("Idempotency-Key")))
        let data = try XCTUnwrap(reply["data"] as? [String: Any])
        XCTAssertEqual(data["jumped"] as? Bool, false)
        XCTAssertEqual(data["step"] as? String, "scheme")
    }

    func testWebPurchaseBackgroundApprovalExpiresBeforeLateOK() async throws {
        try await verifyWebPurchase(arrival: .background, late: true)
    }

    func testWebPurchaseApprovalDuringCheckExpiresBeforeLateOK() async throws {
        try await verifyWebPurchase(arrival: .checking, late: true)
    }

    func testWebPurchaseBackgroundApprovalResumesOnceForTimelyOK() async throws {
        try await verifyWebPurchase(arrival: .background, late: false)
    }

    func testWebPurchaseApprovalDuringCheckResumesOnceForTimelyOK() async throws {
        try await verifyWebPurchase(arrival: .checking, late: false)
    }
}

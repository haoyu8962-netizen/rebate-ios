@testable import Couli
import Router
import Wallet
import WalletCore
import XCTest

/// 金额、规则和收款账号都有效时取出页面回调，再控制刷新回包次序。不能只靠新渲染的按钮置灰。
@MainActor
final class WithdrawFundsStaleSubmitTests: WalletFlowTestCase {
    private static let rulesPath = "/v1/withdrawals/rules"
    private static let payoutPath = "/v1/me/payout-account"

    func testFundsStaleSubmitWhileBothReadsArePending() async throws {
        try await checkStaleSubmit { controller, _, _ in
            XCTAssertNil(controller.state.readError)
            XCTAssertNil(controller.state.payoutError)
        }
    }

    func testFundsStaleSubmitAfterPayoutFailureWhileRulesArePending() async throws {
        try await checkStaleSubmit { controller, rules, payout in
            WalletStubProtocol.release(payout, with: .envelope(code: 50001, data: "null", headers: [:]))
            await waitUntil("未收到收款账号读取失败") { controller.state.payoutError != nil }
            XCTAssertTrue(WalletStubProtocol.heldIds.contains(rules))
        }
    }

    func testFundsStaleSubmitAfterRulesFailureWhilePayoutIsPending() async throws {
        try await checkStaleSubmit { controller, rules, payout in
            WalletStubProtocol.release(rules, with: .envelope(code: 50001, data: "null", headers: [:]))
            await waitUntil("未收到规则读取失败") { controller.state.readError != nil }
            XCTAssertTrue(WalletStubProtocol.heldIds.contains(payout))
        }
    }

    func testFundsStaleSubmitAfterBothReadsFailed() async throws {
        try await checkStaleSubmit(after: failBothReads)
    }

    func testFundsStaleSubmitDuringRetryAfterBothReadsFailed() async throws {
        try await checkStaleSubmit { controller, rules, payout in
            await self.failBothReads(controller, rules, payout)
            self.actions(controller).retry()
            _ = try await self.heldRead(Self.rulesPath)
            _ = try await self.heldRead(Self.payoutPath)
        }
    }

    private func failBothReads(_ controller: WithdrawController, _ rules: Int, _ payout: Int) async {
        for id in [rules, payout] {
            WalletStubProtocol.release(id, with: .envelope(code: 50001, data: "null", headers: [:]))
        }
        await waitUntil("两项读取尚未结算") {
            controller.state.readError != nil && controller.state.payoutError != nil
        }
        XCTAssertTrue(WalletStubProtocol.heldIds.isEmpty)
    }

    private func heldRead(_ path: String) async throws -> Int {
        func held() -> Int? {
            let ids = WalletStubProtocol.heldIds
            return WalletStubProtocol.requests("GET", path).last { ids.contains($0.id) }?.id
        }
        await waitUntil("刷新未发出 \(path)") { held() != nil }
        return try XCTUnwrap(held())
    }

    private func checkStaleSubmit(
        after arrange: @MainActor (WithdrawController, Int, Int) async throws -> Void
    ) async throws {
        let fixture = make()
        let controller = try await withdraw(fixture)
        defer {
            controller.leave()
            for id in WalletStubProtocol.heldIds {
                WalletStubProtocol.release(id, with: .disconnect)
            }
        }
        await typeAmount(controller, "10")
        await waitUntil("初次读取未就绪") {
            controller.state.payout?.bound == true && controller.flow.state.canSubmit
        }
        XCTAssertEqual(controller.state.inputFen, 1000)
        XCTAssertEqual(controller.state.display()?.submitEnabled, true)
        let original = actions(controller)
        let route = fixture.router.path.last?.id
        script.on("GET " + Self.rulesPath, .hold)
        script.on("GET " + Self.payoutPath, .hold)
        // 若错误地发出了提现，也要能观察到是否进一步触发二次验证。
        script.fail("POST /v1/withdrawals", 10003)
        original.retry()
        XCTAssertNil(controller.state.payout, "刷新必须立即清掉旧账号")
        let rules = try await heldRead(Self.rulesPath)
        let payout = try await heldRead(Self.payoutPath)
        try await arrange(controller, rules, payout)
        XCTAssertNil(controller.state.payout)
        XCTAssertEqual(controller.state.inputFen, 1000)
        XCTAssertTrue(posts.isEmpty)

        original.submit()
        XCTAssertEqual(controller.flow.state.phase, .editing, "旧回调不能启动一笔新申请")
        await controller.flow.whenIdle()
        await finishReads(controller)
        await controller.flow.whenIdle()
        await controller.flow.stepUp.whenIdle()
        assertNoSubmission(fixture, controller)
        XCTAssertEqual(fixture.router.path.last?.id, route)
    }

    /// 也要放行在途的读取，防止把旧点击暂存，等账号或规则回来后自动补发。
    private func finishReads(_ controller: WithdrawController) async {
        let held = Set(WalletStubProtocol.heldIds)
        let reads = WalletStubProtocol.requests.filter { $0.method == "GET" && held.contains($0.id) }
        let version = controller.state.version
        let needsRules = reads.contains { $0.path == Self.rulesPath }
        let needsPayout = reads.contains { $0.path == Self.payoutPath }
        for request in reads {
            WalletStubProtocol.release(request.id, with: WalletScript.fallback(request))
        }
        await waitUntil("在途读取未结算") {
            (!needsRules || controller.state.version > version) &&
                (!needsPayout || controller.state.payout?.bound == true)
        }
    }

    private func assertNoSubmission(_ fixture: WalletAppFixture, _ controller: WithdrawController) {
        XCTAssertEqual(fixture.api.calls(WithdrawController.operation), 0)
        XCTAssertEqual(fixture.api.calls(StepUpController.sendOperation), 0)
        XCTAssertEqual(fixture.api.calls(StepUpController.verifyOperation), 0)
        XCTAssertTrue(posts.isEmpty, "旧回调不得提交提现，读取恢复后也不能补发")
        XCTAssertFalse(WalletStubProtocol.requests.contains { $0.path.hasPrefix("/v1/auth/") }, "不能发码、验证或刷新会话")
        XCTAssertNil(controller.flow.stepUp.state)
        XCTAssertNil(controller.flow.state.pending)
    }
}

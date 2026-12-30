@testable import Couli
import UIKit
import Wallet
import WalletCore
import XCTest

/// UI-r4，app-withdraw 收款账号行与时效。用真实页面的可访问按钮检查禁用及恢复，不改资金执行器。
@MainActor
final class WithdrawPayoutReadinessTests: WithdrawVisualTestCase {
    func testOnlyTheCurrentPayoutReadEnablesANewWithdrawal() async throws {
        try A11yTree.enable(self)
        let (host, _) = try await openWithdraw(amount: "10", estimate: "estimated", waitFor: "withdraw.payout")
        let controller = try XCTUnwrap(host.controller)
        let root = try XCTUnwrap(host.window?.rootViewController?.view)
        let version = controller.state.version
        try assertNewWithdrawal(in: root, ready: true)

        // 回到页面时，规则与金额有效，但上一轮已绑定的账号已经失效。
        WalletStubProtocol.install { [server = host.server] request in
            if request.method == "GET", request.path == "/v1/me/payout-account" {
                return .hold
            }
            return server.reply(request)
        }
        controller.retry()
        _ = await host.stable(motion: true) { _ in
            controller.state.version > version && !WalletStubProtocol.heldIds.isEmpty
        }
        let held = try XCTUnwrap(WalletStubProtocol.heldIds.first)
        XCTAssertEqual(controller.state.display()?.submitEnabled, true, "金额与规则不能成为置灰原因")
        XCTAssertNil(controller.state.payout)
        try assertNewWithdrawal(in: root, ready: false)

        WalletStubProtocol.release(held, with: .envelope(code: 50001, data: "null", headers: [:]))
        _ = await host.stable { $0.controller?.state.payoutError != nil }
        try assertNewWithdrawal(in: root, ready: false)
        let retry = try button("withdraw.payoutError.retry", in: root)
        XCTAssertFalse(retry.traits.contains(.notEnabled))
        host.server.install()
        XCTAssertTrue(A11yTree.activate(retry))
        _ = await host.stable {
            $0.controller?.state.payoutError == nil && $0.probes["withdraw.payout"] != nil
        }
        XCTAssertEqual(controller.state.inputFen, 1000)
        try assertNewWithdrawal(in: root, ready: true)
        XCTAssertTrue(submits.isEmpty, "账号恢复不应自动提交")
        host.server.script.on("POST /v1/withdrawals", .hold)
        XCTAssertTrue(try A11yTree.activate(button("withdraw.submit", in: root)))
        await waitUntil("账号恢复后仍无法提交") { !WalletStubProtocol.heldIds.isEmpty }
        XCTAssertEqual(submits.count, 1)
        XCTAssertEqual(submits.first?.json["amount_fen"] as? Int, 1000)
        await releaseHeld()
    }

    func testPayoutReadFailureDoesNotBlockConfirmationOfOriginalWithdrawal() async throws {
        try A11yTree.enable(self)
        let (host, _) = try await openWithdraw(estimate: "estimated", waitFor: "withdraw.payout")
        let root = try XCTUnwrap(host.window?.rootViewController?.view)
        try await enterPending()
        let key = try XCTUnwrap(host.flow?.state.pending?.key)
        WalletStubProtocol.install { [server = host.server] request in
            if request.method == "GET", request.path == "/v1/me/payout-account" {
                return .envelope(code: 50001, data: "null", headers: [:])
            }
            return server.reply(request)
        }
        host.controller?.retry()
        _ = await host.stable { $0.controller?.state.payoutError != nil && $0.probes["pending.confirm"] != nil }
        XCTAssertFalse(has("withdraw.submit"))
        XCTAssertEqual(submits.count, 1)
        let confirm = try button("pending.confirm", in: root)
        XCTAssertFalse(confirm.traits.contains(.notEnabled))
        host.server.script.on("POST /v1/withdrawals", .envelope(code: 40901, data: "null", headers: [:]))
        XCTAssertTrue(A11yTree.activate(confirm))
        await waitUntil("未能确认原申请") { host.flow?.state.pendingNotice != nil && self.submits.count >= 2 }
        XCTAssertEqual(submits.count, 2)
        XCTAssertTrue(submits.allSatisfy { $0.header("Idempotency-Key") == key })
        XCTAssertEqual(submits.first?.body, submits.last?.body)
        XCTAssertEqual(host.flow?.state.pending?.key, key)
        XCTAssertTrue(abandons.isEmpty)
    }

    private func assertNewWithdrawal(in root: UIView, ready: Bool, file: StaticString = #filePath,
                                     line: UInt = #line) throws {
        let submit = try button("withdraw.submit", in: root)
        XCTAssertEqual(submit.traits.contains(.notEnabled), !ready, "收款账号未就绪不可提交", file: file, line: line)
        for id in ["withdraw.payout", "withdraw.sla", "withdraw.irrevocable"] {
            XCTAssertEqual(has(id), ready, id, file: file, line: line)
        }
        XCTAssertTrue(submits.isEmpty, file: file, line: line)
    }

    private func button(_ id: String, in root: UIView) throws -> A11yNode {
        try XCTUnwrap(A11yTree.elements(root).first { $0.id == id && $0.isButton }, "页面缺少按钮 \(id)")
    }
}

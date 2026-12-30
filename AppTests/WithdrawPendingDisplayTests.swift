@testable import Couli
import CouliNetwork
import DesignSystem
import UIKit
import Wallet
import WalletCore
import XCTest

/// UI-r4。挂载生产提现页，通过现有假服务让提交进入在途、未知、作废等状态。
@MainActor
final class WithdrawPendingDisplayTests: WithdrawVisualTestCase {
    func testPendingAndBusyKeepRecoveryActionsWithoutShowingANewApplication() async throws {
        let (host, _) = try await openWithdraw(estimate: "estimated")
        XCTAssertTrue(has("withdraw.amount.box"))
        XCTAssertTrue(has("withdraw.submit"))
        try await enterPending()
        _ = await host.stable { $0.probes["pending.confirm"] != nil && $0.probes["pending.records"] != nil }
        assertOnlyPendingActions()
        let original = try XCTUnwrap(host.flow?.state.pending?.key)

        host.server.script.on("POST /v1/withdrawals", .hold)
        host.flowActions?.confirm()
        _ = await host.stable(motion: true) {
            $0.flow?.state.pendingCardBusy == true && $0.probes["pending.busy"] != nil && !WalletStubProtocol.heldIds
                .isEmpty
        }
        assertOnlyPendingActions()
        let held = try XCTUnwrap(WalletStubProtocol.heldIds.first)
        WalletStubProtocol.release(held, with: .envelope(code: 40901, data: "null", headers: [:]))
        _ = await host.stable { $0.flow?.state.pendingNotice != nil && $0.probes["pending.noticeBlock"] != nil }
        assertOnlyPendingActions()
        XCTAssertEqual(host.flow?.state.pending?.key, original)
        XCTAssertEqual(host.flow?.state.pendingActionsEnabled, true)
        let posts = WalletStubProtocol.requests("POST", "/v1/withdrawals")
        XCTAssertEqual(posts.count, 2)
        XCTAssertTrue(posts.allSatisfy { $0.header("Idempotency-Key") == original })
        XCTAssertEqual(posts.first?.body, posts.last?.body)
    }

    func testOnlyConfirmedAbandonClearsAmountAndPreventsAccidentalResubmission() async throws {
        let (host, _) = try await openWithdraw(estimate: "estimated")
        try await enterPending()
        let controller = try XCTUnwrap(host.controller)
        let original = try XCTUnwrap(host.flow?.state.pending?.key)
        host.flowActions?.askAbandon()
        _ = await host.stable { $0.probes["flow.dialog.primary"] != nil }
        host.flowActions?.cancelAbandon()
        _ = await host.stable { $0.probes["flow.dialog.primary"] == nil && $0.probes["pending.confirm"] != nil }
        XCTAssertEqual(host.flow?.state.pending?.key, original)
        XCTAssertEqual(controller.state.inputFen, 1000)
        XCTAssertTrue(WalletStubProtocol.requests("POST", "/v1/idempotency-keys/abandon").isEmpty)

        host.server.script.ok("POST /v1/idempotency-keys/abandon", #"{"outcome":"abandoned","original":null}"#)
        host.flowActions?.askAbandon()
        _ = await host.stable { $0.probes["flow.dialog.primary"] != nil }
        host.flowActions?.abandon()
        _ = await host.stable {
            $0.flow?.state.pending == nil && $0.flow?.state.canSubmit == true &&
                $0.probes["withdraw.amount.box"] != nil && $0.probes["withdraw.submit"] != nil
        }
        let requests = WalletStubProtocol.requests("POST", "/v1/idempotency-keys/abandon")
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.json["idempotency_key"] as? String, original)
        XCTAssertTrue(controller.state.amountText.isEmpty, "上一笔已明确作废，新申请应从空金额开始")
        XCTAssertNil(controller.state.inputFen)
        XCTAssertEqual(controller.state.estimate, .hidden)
        XCTAssertEqual(controller.state.display()?.submitEnabled, false)
        XCTAssertEqual(WalletStubProtocol.requests("POST", "/v1/withdrawals").count, 1)
    }

    func testPayoutRowIsLockedDuringInitialSubmission() async throws {
        try A11yTree.enable(self)
        let (host, _) = try await openWithdraw(amount: "10", estimate: "estimated", waitFor: "withdraw.payout")
        let root = try XCTUnwrap(host.window?.rootViewController?.view)
        let before = try XCTUnwrap(A11yTree.elements(root).first { $0.id == "withdraw.payout" && $0.isButton })
        XCTAssertFalse(before.traits.contains(.notEnabled))
        host.server.script.on("POST /v1/withdrawals", .hold)
        host.actions?.submit()
        _ = await host.stable(motion: true) {
            $0.flow?.state.phase == .submitting && !WalletStubProtocol.heldIds.isEmpty
        }
        let payout = try XCTUnwrap(A11yTree.elements(root).first { $0.id == "withdraw.payout" && $0.isButton })
        XCTAssertTrue(payout.traits.contains(.notEnabled), "申请正在提交时不能切换收款账号")
        await releaseHeld()
    }

    private func assertOnlyPendingActions(file: StaticString = #filePath, line: UInt = #line) {
        for id in ["pending.confirm", "pending.abandon", "pending.records"] {
            XCTAssertTrue(has(id), "待确认必须保留 \(id)", file: file, line: line)
        }
        for id in ["withdraw.amount.box", "withdraw.all", "withdraw.payout", "withdraw.submit"] {
            XCTAssertFalse(has(id), "同一笔申请待确认时不应再显示 \(id)", file: file, line: line)
        }
    }
}

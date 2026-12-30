@testable import Couli
import Router
import UIKit
import WalletCore
import XCTest

/// UI-r4，my-wallet.js 的「查看申请」。已有可提现摘要时沿用正常路由及实名守卫，只恢复本账号原申请。
@MainActor
final class WalletPendingEntryTests: WalletFlowTestCase {
    func testReturningToWalletShowsOnlyOriginalApplicationAndClearsItOnAccountChange() async throws {
        try A11yTree.enable(self)
        let fixture = make()
        let wallet = try XCTUnwrap(fixture.open(WalletRoutes.wallet))
        let controller = try XCTUnwrap(wallet.controller as? WalletController)
        let canvas = A11yCanvas(wallet.screen())
        defer { canvas.close() }
        let apply = WalletDraftTexts().text("wallet.withdraw")
        let review = "查看申请"
        _ = try await onlyButton(apply, excluding: review, on: canvas)

        let first = try await withdraw(fixture)
        await waitUntil { first.state.payout != nil }
        try await enterPending(first)
        let original = try XCTUnwrap(first.flow.state.pending)
        let version = controller.state.version
        let rules = WalletStubProtocol.requests("GET", "/v1/withdrawals/rules").count
        fixture.router.close(try XCTUnwrap(fixture.router.path.last))
        await waitUntil("回钱包后摘要未刷新") { controller.state.version > version }
        XCTAssertTrue(controller.state.withdrawEnabled, "以正常摘要验证，不绕开 G-W05 旧数据门槛")
        let button = try await onlyButton(review, excluding: apply, on: canvas)
        XCTAssertTrue(A11yTree.activate(button))
        await waitUntil("查看申请未回到提现页") { fixture.router.path.last?.route == WalletRoutes.withdraw }
        let pushed = fixture.router.path.filter { $0.route == WalletRoutes.withdraw }
        XCTAssertEqual(pushed.count, 1)
        XCTAssertEqual(pushed.first?.params, [:])
        XCTAssertEqual(WalletStubProtocol.requests("GET", "/v1/withdrawals/rules").count, rules, "钱包不预取规则")
        try await verifyRestoredPage(fixture, original)
        XCTAssertEqual(posts.count, 1, "查看申请不能自动重发或创建新申请")
        XCTAssertTrue(WalletStubProtocol.requests("POST", "/v1/idempotency-keys/abandon").isEmpty)

        fixture.router.close(try XCTUnwrap(fixture.router.path.last))
        try fixture.switchAccount(to: "user-b")
        await waitUntil { controller.state.owner.account == "user-b" && controller.state.phase == .content }
        _ = try await onlyButton(apply, excluding: review, on: canvas)
        XCTAssertEqual(posts.count, 1)
    }

    private func verifyRestoredPage(_ fixture: WalletAppFixture, _ original: PendingView) async throws {
        let entry = try XCTUnwrap(fixture.page(WalletRoutes.withdraw))
        let controller = try XCTUnwrap(entry.controller as? WithdrawController)
        let canvas = A11yCanvas(entry.screen())
        defer { canvas.close() }
        let restored = await canvas.wait { $0.contains { $0.isButton && $0.id == "pending.confirm" } }
        XCTAssertTrue(restored)
        XCTAssertEqual(controller.flow.state.pending?.key, original.key)
        XCTAssertEqual(controller.flow.state.pending?.summary, original.summary)
        XCTAssertFalse(controller.flow.state.canSubmit)
        XCTAssertFalse(A11yTree.elements(canvas.root).contains { $0.id == "withdraw.submit" })
    }

    private func onlyButton(_ title: String, excluding other: String, on canvas: A11yCanvas) async throws -> A11yNode {
        _ = await canvas.wait(3) { $0.contains { $0.isButton && $0.label == title } }
        let buttons = A11yTree.elements(canvas.root).filter(\.isButton)
        XCTAssertFalse(buttons.contains { $0.label == other }, "不应同时出现 \(other)")
        let matching = buttons.filter { $0.label == title }
        XCTAssertEqual(matching.count, 1, "应有且仅有一个 \(title) 按钮")
        let button = try XCTUnwrap(matching.first)
        XCTAssertFalse(button.traits.contains(.notEnabled))
        return button
    }
}

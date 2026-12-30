@testable import Couli
import UIKit
import WalletCore
import XCTest

/// UI-r4，app-wallet「断网黄条」。真实页面连按重试，在途及再次断网都不能提前撤掉旧数据提示。
@MainActor
final class WalletStaleRetryTests: WalletVisualTestCase {
    override func tearDown() async throws {
        WalletStubProtocol.heldIds.forEach { WalletStubProtocol.release($0, with: .disconnect) }
        await settle()
        try await super.tearDown()
    }

    func testTwoRetryTapsShareOneReadAndKeepTheWarningUntilSuccess() async throws {
        try A11yTree.enable(self)
        let (page, _) = try await openStale()
        let controller = try XCTUnwrap(page.controller)
        let root = try XCTUnwrap(page.window?.rootViewController?.view)
        let cachedAt = try XCTUnwrap(controller.state.staleAt)
        let warning = try text("wallet.stale.text")
        let initialReads = summaryReads
        let retry = try retryButton(in: root)
        XCTAssertFalse(retry.traits.contains(.notEnabled))
        WalletVisualScript.hold(page.script)
        XCTAssertTrue(A11yTree.activate(retry))
        // 两次激活来自同一帧。不能只靠下一帧把按钮置灰。
        A11yTree.activate(retry)
        await waitUntil("未发出重试") { !WalletStubProtocol.heldIds.isEmpty }
        await quietWindow(0.3)
        XCTAssertEqual(summaryReads, initialReads + 1)
        XCTAssertEqual(WalletStubProtocol.heldIds.count, 1)
        XCTAssertEqual(controller.state.staleAt, cachedAt)
        XCTAssertFalse(controller.state.withdrawEnabled)
        XCTAssertEqual(try text("wallet.stale.text"), warning)
        let loading = try retryButton(in: root)
        XCTAssertEqual(loading.label, texts.text("state.loading"))
        XCTAssertTrue(loading.traits.contains(.notEnabled))

        // GET 断连后 ApiClient 还会执行一次传输重试，第二次也要回答断网，不能继续挂起。
        WalletVisualScript.offline(page.script)
        WalletStubProtocol.heldIds.forEach { WalletStubProtocol.release($0, with: .disconnect) }
        _ = await page.stable { _ in !controller.state.refreshing }
        XCTAssertEqual(summaryReads, initialReads + 2, "一次用户操作加一次断线自动重试")
        XCTAssertEqual(controller.state.staleAt, cachedAt)
        XCTAssertTrue(controller.state.staleNetwork)
        XCTAssertFalse(controller.state.withdrawEnabled)
        XCTAssertEqual(try text("wallet.stale.text"), warning)
        let next = try retryButton(in: root)
        XCTAssertEqual(next.label, texts.text("wallet.retry"))
        XCTAssertFalse(next.traits.contains(.notEnabled))

        try WalletVisualScript.summary(page.script, "normal")
        XCTAssertTrue(A11yTree.activate(next))
        _ = await page.stable { _ in controller.state.staleAt == nil && !controller.state.refreshing }
        XCTAssertEqual(summaryReads, initialReads + 3)
        XCTAssertNil(page.probes["wallet.stale"])
        XCTAssertTrue(controller.state.withdrawEnabled)
        XCTAssertTrue(WalletStubProtocol.requests("POST", "/v1/withdrawals").isEmpty)
    }

    private var summaryReads: Int {
        WalletStubProtocol.requests("GET", "/v1/wallet/summary").count
    }

    private func retryButton(in root: UIView) throws -> A11yNode {
        try XCTUnwrap(A11yTree.elements(root).first { $0.isButton && $0.id == "wallet.stale.retry" })
    }
}

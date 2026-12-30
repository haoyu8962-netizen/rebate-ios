@testable import Couli
import DesignSystem
import UIKit
import WalletCore
import XCTest

/// UI-r4。断网缓存里的重试必须能被读屏单独操作，只重新读取摘要。
@MainActor
final class WalletStaleRetryPageTests: WalletVisualTestCase {
    func testRetryRemainsAccessibleOnCachedWalletAndRefreshesSummaryOnce() async throws {
        try A11yTree.enable(self)
        let (page, _) = try await openStale()
        let controller = try XCTUnwrap(page.controller)
        XCTAssertTrue(controller.state.staleNetwork)
        XCTAssertFalse(controller.state.withdrawEnabled)
        let root = try XCTUnwrap(page.window?.rootViewController?.view)
        let retries = A11yTree.elements(root).filter { $0.isButton && $0.label == texts.text("wallet.retry") }
        XCTAssertEqual(retries.count, 1, "断网缓存页需要且只需要一个重试按钮")
        let retry = try XCTUnwrap(retries.first)
        XCTAssertFalse(retry.traits.contains(.notEnabled))
        XCTAssertGreaterThanOrEqual(retry.frame.width, CouliHitTarget.minimum - 0.5)
        XCTAssertGreaterThanOrEqual(retry.frame.height, CouliHitTarget.minimum - 0.5)

        let reads = WalletStubProtocol.requests("GET", "/v1/wallet/summary").count
        try WalletVisualScript.summary(page.script, "normal")
        XCTAssertTrue(A11yTree.activate(retry))
        _ = await page.stable {
            controller.state.staleAt == nil && controller.state.phase == .content && $0.probes["wallet.stale"] == nil
        }
        XCTAssertEqual(WalletStubProtocol.requests("GET", "/v1/wallet/summary").count, reads + 1)
        XCTAssertTrue(WalletStubProtocol.requests("POST", "/v1/withdrawals").isEmpty)
        XCTAssertTrue(controller.state.withdrawEnabled)
        XCTAssertFalse(A11yTree.elements(root).contains { $0.isButton && $0.label == texts.text("wallet.retry") })
    }
}

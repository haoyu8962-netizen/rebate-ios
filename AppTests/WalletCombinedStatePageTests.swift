@testable import Couli
import DesignSystem
import Foundation
import WalletCore
import XCTest

/// UI-r4 的 est-mixed、neg-off。只在测试内组合真实摘要字段，不修改契约向量。
@MainActor
final class WalletCombinedStatePageTests: WalletVisualTestCase {
    func testMixedCreditPeriodsShowMonthThenOverdueNotice() async throws {
        var object = try WalletVisualData.summary("normal")
        object["credit_overdue"] = true
        let page = try await mount(object)
        let summary = try XCTUnwrap(page.controller?.state.summary)
        XCTAssertTrue(summary.creditOverdue)
        XCTAssertEqual(summary.nextCreditPeriod, "2026-10")
        let month = texts.format("wallet.earliest", ["month": "10 月"])
        let overdue = texts.text("wallet.overdue")
        let labels = page.probes.records.values
        let period = try XCTUnwrap(labels.first { $0.text.contains(month) }, "其他订单需要核对时仍有可用的预计结算月份")
        let notice = try XCTUnwrap(labels.first { $0.text.contains(overdue) })
        if period.id == notice.id {
            let lines = period.text.components(separatedBy: .newlines)
            XCTAssertLessThan(try XCTUnwrap(lines.firstIndex { $0.contains(month) }),
                              try XCTUnwrap(lines.firstIndex { $0.contains(overdue) }))
        } else {
            XCTAssertLessThanOrEqual(period.rect.maxY, notice.rect.minY + 0.5, "核对提示排在预计月份下一行")
        }
    }

    func testNegativeBalanceTakesPriorityWhenWithdrawalsAreAlsoDisabled() async throws {
        var object = try WalletVisualData.summary("negative")
        object["withdraw_enabled"] = false
        let page = try await mount(object)
        XCTAssertEqual(page.controller?.state.withdrawEnabled, false)
        XCTAssertNotNil(page.probes["wallet.negative"])
        XCTAssertEqual(try text("wallet.negative.line2"), texts.text("error.30302"))
        XCTAssertNil(page.probes["wallet.disabledReason"], "抵扣完成前仅提示待抵扣")
        XCTAssertFalse(allTexts.contains(texts.text("error.30306")))
    }

    private func mount(_ object: [String: Any]) async throws -> WalletVisualHost {
        let page = try fresh()
        try WalletVisualScript.summary(page.script, object: object)
        try await page.showWallet()
        _ = await page.stable { $0.controller?.state.phase == .content && $0.probes["wallet.estimate"] != nil }
        return page
    }
}

@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import SwiftUI
import UIKit
import Wallet
import WalletCore
import XCTest

/// §2.7 状态矩阵的页面级状态：待确认卡在三种 phase 都显示（共性第 2、67、76 条，brief §9 第 6 条）、加载 / 读取失败、深色令牌、840 限宽。
@MainActor
final class WithdrawVisualStateTests: WithdrawVisualTestCase {
    /// 前一个组合进入待确认（本机未决记录留在同一后端），新组合冷启动进页，rules 按 `first` 回答。
    private func coldStartPending(first: WalletStubProtocol.Reply?,
                                  needProbes: Bool) async throws -> WithdrawVisualHost {
        try await openWithdraw(estimate: "estimated", needProbes: false)
        try await enterPending()
        let host = try await freshPage(estimate: "estimated")
        host.server.setFirst(first)
        try await host.show()
        // 待确认记录由 refreshPending 异步读回；rules 挂起时页面有转圈，不比像素
        _ = await host.stable(motion: true) {
            $0.flow?.state.pending != nil && (!needProbes || $0.probes["pending.alert"] != nil)
        }
        return host
    }

    /// 守卫（底版绿）：rules 加载中 / 读取失败时待确认卡的按钮照常可用（只看执行层，不等测量）。
    func testPendingUsableWhileRulesLoadingOrFailed() async throws {
        let loading = try await coldStartPending(first: .hold, needProbes: false)
        XCTAssertEqual(loading.controller?.state.phase, .loading)
        XCTAssertEqual(loading.flow?.state.pendingActionsEnabled, true, "加载中确认 / 放弃可用")
        let failed = try await coldStartPending(
            first: .envelope(code: 50001, data: "null", headers: [:]),
            needProbes: false
        )
        await waitUntil("没有进读取失败") { failed.controller?.state.phase == .error }
        XCTAssertEqual(failed.flow?.state.pendingActionsEnabled, true, "读取失败确认 / 放弃可用")
    }

    /// 视觉：三种 phase 都有同一张卡（提示块 + 两按钮）。
    func testPendingCardInAllPhases() async throws {
        let content = try await coldStartPending(first: nil, needProbes: true)
        _ = content
        XCTAssertTrue(has("pending.alert"))
        XCTAssertTrue(has("pending.abandon"))
        _ = try await coldStartPending(first: .hold, needProbes: true)
        XCTAssertTrue(has("pending.alert"), "加载中")
        _ = try await coldStartPending(first: .envelope(code: 50001, data: "null", headers: [:]), needProbes: true)
        XCTAssertTrue(has("pending.confirm"), "读取失败")
    }

    /// 无稿：提现页读取失败（ErrorState、不显示 ¥0）、重试只多一次 rules。
    func testReadErrorNotZeroFilledRetryOnce() async throws {
        let host = try await freshPage()
        host.server.setFirst(.envelope(code: 50001, data: "null", headers: [:]))
        try await host.show()
        await waitUntil("没有进读取失败") { host.controller?.state.phase == .error }
        XCTAssertNil(host.controller?.state.rules, "金额 null 不补 0")
        XCTAssertFalse(pageTexts.contains { $0.contains(WithdrawVisualData.money(0)) }, "不显示 ¥0")
        host.server.setFirst(nil)
        let before = WalletStubProtocol.requests("GET", "/v1/withdrawals/rules").count
        host.actions?.retry()
        await waitUntil("重试没有恢复") { host.controller?.state.phase == .content }
        XCTAssertEqual(WalletStubProtocol.requests("GET", "/v1/withdrawals/rules").count, before + 1, "重试只多一次 rules")
    }

    /// W55 深色令牌（WithdrawDark）：画布、白卡面、链接色、底栏透出画布色。
    func testW55DarkTokens() async throws {
        let (_, image) = try await openWithdraw(
            amount: "10",
            estimate: "estimated",
            canvas: .init(height: 1119, dark: true)
        )
        try background(image, "withdraw.balance", CouliColor.backgroundSurface, dark: true, "卡片深色面")
        try XCTAssertGreaterThan(
            count(image, in: rect("withdraw.all.label"), near: pixel(CouliColor.textLink, dark: true), tolerance: 30),
            10,
            "【全部提现】深色链接色"
        )
        let bar = try rect("withdraw.bottom")
        let strip = CGRect(x: bar.minX + 2, y: bar.minY + 2, width: 10, height: max(bar.height - 4, 4))
        XCTAssertGreaterThan(
            share(image, in: strip, near: pixel(CouliColor.backgroundCanvas, dark: true), tolerance: 4),
            0.9,
            "底栏无底色"
        )
        try background(image, "withdraw.sla", CouliColor.backgroundMuted, dark: true, minimum: 0.4, "INFO 深色底")
    }

    /// 深色待确认：只留待确认卡（警告令牌底、白卡深色面），新申请表单整块不出现（app-withdraw「提交结果待确认」）。
    /// 金额取本机未决记录、收款账号取服务端当前绑定的脱敏串（BR-WDR-07 细则）；表单里再改金额、再触发提交都不产生第二笔。
    func testW56DarkPendingTokens() async throws {
        let (host, _) = try await openWithdraw(estimate: "estimated", canvas: .init(height: 1119, dark: true))
        // 对照：待确认之前这些测量与系统输入框都在，后面的「不出现」才有意义
        for id in Self.formProbes {
            XCTAssertTrue(has(id), "待确认之前应有 \(id)")
        }
        XCTAssertEqual(textFieldCount(host), 1, "待确认之前有金额输入框")
        try await enterPending()
        let image = await host.stable {
            $0.flow?.state.pending != nil && $0.controller?.state.payout?.bound == true
                && $0.probes["pending.alert"] != nil && $0.probes["pending.records"] != nil
        }
        let shot = try XCTUnwrap(image)
        try background(shot, "pending.alert", CouliColor.statusWarningBackground, dark: true, minimum: 0.35, "深色警告底")
        let card = try rect("pending.card")
        let edge = CGRect(x: card.minX + 2, y: card.midY, width: 6, height: 20)
        XCTAssertGreaterThan(
            share(shot, in: edge, near: pixel(CouliColor.backgroundSurface, dark: true), tolerance: 4),
            0.9,
            "卡外缘是深色卡面，不是整卡警告色"
        )
        try assertOnlyOriginalSummary(host)

        let key = try XCTUnwrap(host.flow?.state.pending?.key)
        // 换成另一个可提金额（样例上限 ¥12）：【提交】的金额条件成立，拦下它的只能是待确认
        try await enter("5")
        try assertOnlyOriginalSummary(host)
        XCTAssertEqual(host.controller?.state.inputFen, 500, "表单金额已改，卡上仍须是原金额")
        XCTAssertEqual(host.controller?.state.display()?.submitEnabled, true, "金额本身合法，拦下的只能是待确认")
        XCTAssertEqual(host.flow?.state.canSubmit, false, "待确认时不能提交新申请")
        host.actions?.submit()
        XCTAssertEqual(host.flow?.state.phase, .pending, "再触发提交不得进入提交中")
        // 假网络异步记请求，留够时间再数
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(submits.count, 1, "待确认时再触发提交不得发出第二笔")
        XCTAssertEqual(submits.first?.header("Idempotency-Key"), key, "卡上是原来那一笔的键")
        XCTAssertEqual(host.flow?.state.pending?.key, key, "原键不变")
        XCTAssertEqual(host.flow?.state.pendingActionsEnabled, true, "确认 / 放弃仍可用")
    }

    /// 新申请表单的测量：金额框、输入、【全部提现】、收款账号行、【提交】及底栏。
    private static let formProbes = [
        "withdraw.amount.box", "withdraw.amount.input", "withdraw.all", "withdraw.payout", "withdraw.submit",
        "withdraw.bottom",
    ]

    /// 卡上是原金额与脱敏账号、三个去处都在，且没有任何新申请表单。
    private func assertOnlyOriginalSummary(_ host: WithdrawVisualHost, file: StaticString = #filePath,
                                           line: UInt = #line) throws {
        XCTAssertEqual(try text("pending.title"), texts.text("pending_confirm.title"), file: file, line: line)
        let desc = try text("pending.desc", file: file, line: line)
        XCTAssertTrue(desc.contains(WithdrawVisualData.money(1000)), "原金额取未决记录：\(desc)", file: file, line: line)
        XCTAssertTrue(desc.contains("支付宝 138****5678"), "脱敏收款账号：\(desc)", file: file, line: line)
        XCTAssertFalse(pageTexts.contains { $0.range(of: "[0-9]{11}", options: .regularExpression) != nil },
                       "不出现完整账号", file: file, line: line)
        for id in ["pending.abandon", "pending.confirm", "pending.records"] {
            XCTAssertTrue(has(id), "待确认须保留 \(id)", file: file, line: line)
        }
        for id in Self.formProbes {
            XCTAssertFalse(has(id), "待确认时不应出现 \(id)", file: file, line: line)
        }
        XCTAssertEqual(host.probes.ids(prefix: "withdraw.quick."), [], "待确认时没有快捷档位", file: file, line: line)
        XCTAssertEqual(textFieldCount(host), 0, "待确认时没有任何输入框", file: file, line: line)
    }

    /// 窗口里系统输入框的个数（不依赖测量桥）。
    private func textFieldCount(_ host: WithdrawVisualHost) -> Int {
        func count(_ view: UIView) -> Int {
            (view is UITextField ? 1 : 0) + view.subviews.reduce(0) { $0 + count($1) }
        }
        return host.window.map(count) ?? 0
    }

    /// 840：内容限宽 600 居中；卡内 568；【提交】568；底栏铺满。
    func testW840ContentWidth() async throws {
        try await openWithdraw(canvas: .init(width: 840, height: 1000))
        let card = try rect("withdraw.balance")
        assertNear(card.width, 568, 1, "内容 600 − 边距 32")
        assertNear(card.midX, 420, 1, "居中")
        try assertNear(rect("withdraw.submit").width, 568, 1, "【提交】同宽")
        try assertNear(rect("withdraw.bottom").width, 840, 1, "底栏铺满")
    }
}

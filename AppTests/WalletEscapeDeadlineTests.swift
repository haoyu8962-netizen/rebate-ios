@testable import Couli
import Foundation
import UIKit
import WalletCore
import XCTest

// PR 合并阻断：说明半屏的正文一旦能被读屏找到，用户就有权立即「返回」。
// 正文首次可达时只发一次返回手势，从手势发出起 0.8 秒正文必须消失，不先等展示结束。
// 是否赶上系统转场只写进诊断附件，不参与判定。

/// 一次「打开说明 → 正文首次可达即返回 → 0.8 秒判定 → 系统控制器与窗口复原」的完整检查。
@MainActor
private struct WalletEscapeDeadlineCheck {
    static let bodyID = "wallet.help.text"

    let label: String
    let window: UIWindow
    let root: UIViewController
    let wasKey: Bool
    let routes: () -> [String?]

    init(label: String, window: UIWindow, routes: @escaping () -> [String?]) throws {
        self.label = label
        self.window = window
        self.routes = routes
        root = try XCTUnwrap(window.rootViewController, "\(label)：窗口没有根控制器")
        wasKey = window.isKeyWindow
    }

    func run(_ trigger: A11yNode) async throws {
        XCTAssertNil(root.presentedViewController, "\(label)：前提是没有其他弹层")
        XCTAssertNil(A11yTree.node(Self.bodyID, in: window), "\(label)：前提是说明还没打开")
        XCTAssertTrue(trigger.isButton, "\(label) 是按钮")
        let routesBefore = routes()
        XCTAssertTrue(A11yTree.activate(trigger), "\(label) 没有接住双击")

        let found = await firstReachableBody()
        let body = try XCTUnwrap(found, "\(label)：说明半屏没有打开")
        let sheet = try XCTUnwrap(root.presentedViewController, "\(label)：说明不是系统半屏")
        let requestsBefore = requestLines
        let presenting = sheet.isBeingPresented
        let handled = A11yTree.escape(from: body.object)
        await quietWindow(0.8)
        let remaining = A11yTree.node(Self.bodyID, in: window)
        let dismissing = sheet.isBeingDismissed

        attach(presenting: presenting, dismissing: dismissing)
        XCTAssertTrue(handled, "\(label)：半屏没有接住读屏「返回」手势（A11Y-02）")
        XCTAssertNil(remaining, "\(label)：「返回」手势发出 0.8 秒后正文还在")
        assertNoFundsAction(since: requestsBefore, stage: "0.8 秒时")

        await assertRestored(sheet)
        XCTAssertEqual(routes(), routesBefore, "\(label)：返回手势只关说明，不能换页")
        assertNoFundsAction(since: requestsBefore, stage: "复原后")
    }

    /// 正文首次出现在无障碍树里就立刻交还，不等展示结束。上限只防止用例挂死，不判快慢。
    private func firstReachableBody() async -> A11yNode? {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let body = A11yTree.node(Self.bodyID, in: window) {
                return body
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    private var requestLines: [String] {
        WalletStubProtocol.requests.map { "\($0.method) \($0.path)" }
    }

    private func assertNoFundsAction(since before: [String], stage: String) {
        XCTAssertEqual(requestLines, before, "\(label)：\(stage)，关闭说明不该发任何请求（D10-1248 ③）")
        XCTAssertEqual(WalletStubProtocol.requests("POST", "/v1/withdrawals").count, 0,
                       "\(label)：\(stage)，没有提现请求")
        XCTAssertEqual(WalletStubProtocol.requests("POST", "/v1/idempotency-keys/abandon").count, 0,
                       "\(label)：\(stage)，没有放弃请求")
        XCTAssertEqual(WalletStubProtocol.requests("POST", "/v1/auth/step-up").count, 0,
                       "\(label)：\(stage)，没有二次验证")
    }

    /// 系统控制器真正撤下、原窗口与原页面恢复可操作。
    private func assertRestored(_ sheet: UIViewController) async {
        await waitUntil("\(label)：系统半屏没有撤下，或问号没有恢复可用", timeout: 10) {
            root.presentedViewController == nil && sheet.viewIfLoaded?.window == nil
                && A11yTree.element(labelled: label, in: window) != nil
        }
        XCTAssertNil(root.presentedViewController, "\(label)：根控制器不再呈现弹层")
        XCTAssertNil(sheet.presentingViewController, "\(label)：半屏控制器已脱离呈现关系")
        XCTAssertNil(sheet.viewIfLoaded?.window, "\(label)：半屏视图已离开窗口")
        XCTAssertNil(A11yTree.node(Self.bodyID, in: window), "\(label)：复原后没有残留正文")
        XCTAssertTrue(window.rootViewController === root, "\(label)：窗口仍是原来的根控制器")
        XCTAssertTrue(root.viewIfLoaded?.window === window, "\(label)：原页面仍在原窗口")
        XCTAssertFalse(window.isHidden, "\(label)：原窗口仍可见")
        XCTAssertEqual(window.isKeyWindow, wasKey, "\(label)：主窗口状态已复原")
    }

    /// 只记两个转场标志，不含页面内容、金额或账号。
    private func attach(presenting: Bool, dismissing: Bool) {
        XCTContext.runActivity(named: "说明半屏转场诊断") { activity in
            let report = XCTAttachment(
                string: "escape.isBeingPresented=\(presenting)\nafter800ms.isBeingDismissed=\(dismissing)"
            )
            report.lifetime = .keepAlways
            activity.add(report)
        }
    }
}

@MainActor
final class WalletEscapeDeadlineTests: WalletVisualTestCase {
    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    func testWalletHelpClosesWithinDeadlineWhenEscapedAsSoonAsReachable() async throws {
        let (page, _) = try await openWallet("normal")
        let window = try XCTUnwrap(page.window)
        let labels = ["wallet.help.estimated_label", "wallet.help.pending_paused_label", "wallet.help.frozen_label"]
            .map(texts.text).filter { !$0.isEmpty }
        let available = labels.compactMap { A11yTree.element(labelled: $0, in: window) }.first
        let trigger = try XCTUnwrap(available, "前提：钱包页至少一个问号（\(labels)）")
        let router = page.fixture.router

        let check = try WalletEscapeDeadlineCheck(label: trigger.label, window: window) {
            router.path.map(\.route)
        }
        try await check.run(trigger)

        XCTAssertEqual(page.controller?.state.phase, .content, "钱包页仍在正常内容态")
    }
}

@MainActor
final class WithdrawEscapeDeadlineTests: WithdrawVisualTestCase {
    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    func testFeeHelpClosesWithinDeadlineWhenEscapedAsSoonAsReachable() async throws {
        let (host, _) = try await openWithdraw(amount: "10", estimate: "estimated", waitFor: "withdraw.estimate.help")
        let window = try XCTUnwrap(host.window)
        let label = texts.text("wallet.help.fee_tax_label")
        XCTAssertFalse(label.isEmpty, "前提：问号有读屏名称")
        let trigger = try XCTUnwrap(A11yTree.element(labelled: label, in: window), "预计到账没有问号")
        let flow = try XCTUnwrap(host.flow, "提现页没有执行器")
        let router = host.fixture.router

        let check = try WalletEscapeDeadlineCheck(label: label, window: window) {
            router.path.map(\.route)
        }
        try await check.run(trigger)

        XCTAssertFalse(flow.state.phase == .pending, "没有进待确认")
        XCTAssertTrue(flow.state.pending == nil, "没有留下待确认记录")
        XCTAssertTrue(flow.state.abandonConfirmKey == nil, "没有弹出放弃确认")
        XCTAssertEqual(host.controller?.state.amountText, "10", "已输入的金额不变")
    }
}

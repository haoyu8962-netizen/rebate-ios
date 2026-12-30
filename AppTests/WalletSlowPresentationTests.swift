@testable import Couli
import Foundation
import UIKit
import WalletCore
import XCTest

// #49 首轮失败的本地诊断：沿用 A11yWalletTests 的访问时序（双击 → 0.6 秒 → 立刻返回 → 0.8 秒），只把测试窗口的图层时间放慢。
// 转场状态只写进附件，不参与判定；附件不含正文、金额或账号。

/// 各触发点的时刻（从双击起算）与系统半屏控制器的转场状态。
@MainActor
private struct WalletPresentationTrace {
    private let start = ProcessInfo.processInfo.systemUptime
    private(set) var lines: [String] = []

    mutating func mark(_ point: String, _ sheet: UIViewController?) {
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        let state = "presented=\(sheet != nil) entering=\(sheet?.isBeingPresented == true) "
            + "leaving=\(sheet?.isBeingDismissed == true) coordinator=\(sheet?.transitionCoordinator != nil) "
            + "inWindow=\(sheet?.viewIfLoaded?.window != nil)"
        lines.append("\(point) +\(elapsed)ms \(state)")
    }

    func attach(speed: Float) {
        XCTContext.runActivity(named: "说明半屏慢速转场诊断") { activity in
            let report = XCTAttachment(string: (["layer.speed=\(speed)"] + lines).joined(separator: "\n"))
            report.lifetime = .keepAlways
            activity.add(report)
        }
    }
}

@MainActor
final class WalletSlowPresentationTests: WalletVisualTestCase {
    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    func testHelpClosesWithEscapeWhenPresentationIsSlow() async throws {
        try await checkEscape(speed: 0.40)
    }

    private func checkEscape(speed: Float) async throws {
        let (page, _) = try await openWallet("normal")
        let window = try XCTUnwrap(page.window)
        let root = try XCTUnwrap(window.rootViewController)
        let labels = ["wallet.help.estimated_label", "wallet.help.pending_paused_label", "wallet.help.frozen_label"]
            .map(texts.text).filter { !$0.isEmpty }
        let available = labels.compactMap { A11yTree.element(labelled: $0, in: window) }.first
        let trigger = try XCTUnwrap(available, "前提：钱包页至少一个问号")
        let oldSpeed = window.layer.speed
        window.layer.speed = speed
        defer { window.layer.speed = oldSpeed }

        var trace = WalletPresentationTrace()
        defer { trace.attach(speed: speed) }
        XCTAssertTrue(A11yTree.activate(trigger), "问号没有接住双击")
        await quietWindow(0.6)
        let found = A11yTree.node("wallet.help.text", in: window)
        let presented = root.presentedViewController
        trace.mark("escape.before bodyFound=\(found != nil)", presented)
        let body = try XCTUnwrap(found, "0.6 秒时说明半屏没有打开")
        let before = WalletStubProtocol.requests.count
        XCTAssertTrue(A11yTree.escape(from: body.object), "半屏没有接住读屏「返回」手势（A11Y-02）")
        trace.mark("escape.after", presented)
        await quietWindow(0.8)
        let closed = A11yTree.node("wallet.help.text", in: window) == nil
        trace.mark("deadline bodyGone=\(closed)", presented)
        XCTAssertTrue(closed, "「返回」手势发出 0.8 秒后正文还在")
        XCTAssertEqual(WalletStubProtocol.requests.count, before, "关闭说明不该发任何请求（D10-1248 ③）")

        let sheet = try XCTUnwrap(presented, "说明不是系统半屏")
        await waitUntil("系统半屏控制器最终没有撤下", timeout: 10) {
            root.presentedViewController == nil && sheet.viewIfLoaded?.window == nil
        }
        trace.mark("final", sheet)
        XCTAssertEqual(WalletStubProtocol.requests.count, before, "半屏撤下后也不该有任何请求")
    }
}

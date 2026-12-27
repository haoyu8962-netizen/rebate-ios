@testable import Couli
import DesignSystem
import Me
import MeCore
import Privacy
import SwiftUI
import UIKit
import XCTest

@MainActor
final class MeOverlayLifetimeTests: MeTestCase {
    private func overlays(_ fixture: MeAppFixture) -> MeOverlays {
        MeOverlays(cs: fixture.me.cs, withdraw: fixture.me.deps.withdraw, me: fixture.me)
    }

    func testDismissOfOldSheetDoesNotCloseNewerServiceRequest() throws {
        let fixture = make()
        let entry = try XCTUnwrap(fixture.me.cs)
        entry.open(from: "Login")
        let first = overlays(fixture).serviceSheet
        let old = try XCTUnwrap(first.wrappedValue)
        entry.open(from: "Settings")
        let second = overlays(fixture).serviceSheet
        let current = try XCTUnwrap(second.wrappedValue)
        XCTAssertNotEqual(old.serial, current.serial)
        first.wrappedValue = nil
        XCTAssertEqual(entry.sheet, current)
        second.wrappedValue = nil
        XCTAssertNil(entry.sheet)
    }

    private func alert(in root: UIViewController, replacing prior: UIAlertController? = nil) async throws
        -> UIAlertController {
        await waitUntil("须显示当前清理提示") {
            guard let controller = root.presentedViewController as? UIAlertController else { return false }
            return controller !== prior && !controller.isBeingPresented && controller.viewIfLoaded?.window != nil
        }
        let alert = try XCTUnwrap(root.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.preferredStyle, .alert)
        XCTAssertEqual(alert.actions.count, 2)
        XCTAssertEqual(alert.actions.filter { $0.style == .cancel }.map(\.title), ["关闭"])
        XCTAssertEqual(alert.actions.filter { $0.style == .default }.map(\.title), ["重试"])
        let nodes = A11yTree.elements(alert.view)
        for label in ["关闭", "重试"] {
            let button = try XCTUnwrap(nodes.first { $0.label == label && $0.traits.contains(.button) })
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        return alert
    }

    func testCleanupFailureRetryAndDismissAreBoundToOriginalAttempt() async throws {
        try A11yTree.enable(self)
        let fixture = make()
        let me = fixture.me
        let state = me.deps.withdraw
        let canvas = A11yCanvas(AnyView(Color.white.modifier(overlays(fixture))), width: 320, size: .accessibility3)
        defer { canvas.close() }
        await canvas.pump()
        let host = try XCTUnwrap(canvas.window.rootViewController)
        let start = try XCTUnwrap(fixture.open("PrivacyCenter"))
        start.appeared()
        let center = try XCTUnwrap(start.controller() as? PrivacyCenterController)
        fixture.local.markGuideClosed(5)
        fixture.localFile.failDelete = true
        me.retryWithdrawal = { fixture.runner.retryIfPending() }
        PrivacyCenterActions.make(center, center.state).askWithdraw()
        PrivacyCenterActions.make(center, center.state).confirmWithdraw(try XCTUnwrap(center.state.dialog))
        let first = try await alert(in: host)
        XCTAssertEqual(first.title, me.deps.texts.text("privacy_center.withdraw_failed"))
        let id = try XCTUnwrap(state.failed)
        me.retryWithdrawCleanup(id)
        let next = try XCTUnwrap(state.failed)
        XCTAssertNotEqual(next, id)
        await canvas.pump()
        let retry = try await alert(in: host, replacing: first)
        me.dismissWithdrawFailed(id)
        me.retryWithdrawCleanup(id)
        XCTAssertEqual(state.failed, next)
        let label = try XCTUnwrap(A11yTree.elements(retry.view).first { $0.label == retry.title })
        XCTAssertTrue(A11yTree.escape(from: label.object) || retry.accessibilityPerformEscape())
        await waitUntil("返回仅关闭，不自动重试") { host.presentedViewController == nil && state.failed == nil }
        XCTAssertEqual(me.privacy.state.decision, .basicMode)
        XCTAssertNil(fixture.local.guideClosedAt)
        fixture.localFile.failDelete = false
        XCTAssertTrue(fixture.runner.retryIfPending())
    }

    func testRapidCleanupChangesShowLatestFailureUntilSuccess() async throws {
        try A11yTree.enable(self)
        let fixture = make()
        let me = fixture.me
        var attempts = 0
        me.retryWithdrawal = {
            attempts += 1
            return attempts >= 3
        }
        let canvas = A11yCanvas(AnyView(Color.white.modifier(overlays(fixture))))
        defer { canvas.close() }
        await canvas.pump()
        let host = try XCTUnwrap(canvas.window.rootViewController)
        me.deps.withdraw.failed = 70
        var prior: UIAlertController?
        for turn in 1...3 {
            let request = try XCTUnwrap(me.deps.withdraw.failed)
            let prompt = try await alert(in: host, replacing: prior)
            me.retryWithdrawCleanup(request)
            me.retryWithdrawCleanup(request)
            await canvas.pump()
            XCTAssertEqual(attempts, turn)
            XCTAssertNotEqual(me.deps.withdraw.failed, request)
            prior = prompt
        }
        await waitUntil("重试成功后不再显示失败") { host.presentedViewController == nil && me.deps.withdraw.failed == nil }
        XCTAssertEqual(attempts, 3)
    }

    func testCleanupWaitsForPreviousConfirmationToClose() async throws {
        try A11yTree.enable(self)
        let fixture = make()
        let state = fixture.me.deps.withdraw
        let canvas = A11yCanvas(AnyView(Color.white.modifier(overlays(fixture))))
        defer { canvas.close() }
        await canvas.pump()
        let root = try XCTUnwrap(canvas.window.rootViewController)
        let old = UIAlertController(title: "撤回同意", message: nil, preferredStyle: .alert)
        old.addAction(UIAlertAction(title: "取消", style: .cancel))
        root.present(old, animated: true)
        await waitUntil("确认框启动") { !old.isBeingPresented && old.viewIfLoaded?.window != nil }
        old.dismiss(animated: true)
        state.failed = 8
        await canvas.pump()
        let shown = try await alert(in: root, replacing: old)
        XCTAssertEqual(shown.title, fixture.me.deps.texts.text("privacy_center.withdraw_failed"))
        fixture.me.dismissWithdrawFailed(8)
        await waitUntil("只关本次提示") { root.presentedViewController == nil }
    }

    func testReplacedFailureDuringAnimationDoesNotLeaveModalBehind() async throws {
        try A11yTree.enable(self)
        let fixture = make()
        let state = fixture.me.deps.withdraw
        let canvas = A11yCanvas(AnyView(Color.white.modifier(overlays(fixture))))
        defer { canvas.close() }
        await canvas.pump()
        let root = try XCTUnwrap(canvas.window.rootViewController)
        state.failed = 7
        await waitUntil("初次提示") { root.presentedViewController != nil }
        state.failed = 8
        await canvas.pump(0.04)
        state.failed = 9
        await canvas.pump(0.04)
        state.failed = nil
        await waitUntil("最终清理成功，正在切换的旧提示也须消失") { root.presentedViewController == nil }
        await canvas.pump()
        XCTAssertNil(root.presentedViewController)
        XCTAssertNil(state.failed)
    }

    func testCleanupAlertOverServiceSheetDoesNotCloseIt() async throws {
        try A11yTree.enable(self)
        let fixture = make()
        let me = fixture.me
        let canvas = A11yCanvas(AnyView(Color.white.modifier(overlays(fixture))))
        defer { canvas.close() }
        await canvas.pump()
        let root = try XCTUnwrap(canvas.window.rootViewController)
        me.cs.open(from: "Me")
        await waitUntil("客服页面已显示") {
            guard let sheet = root.presentedViewController else { return false }
            return !sheet.isBeingPresented && sheet.viewIfLoaded?.window != nil
        }
        let sheet = try XCTUnwrap(root.presentedViewController)
        let request = try XCTUnwrap(me.cs.sheet)
        me.deps.withdraw.failed = 42
        let current = try await alert(in: sheet)
        XCTAssertEqual(current.title, me.deps.texts.text("privacy_center.withdraw_failed"))
        me.dismissWithdrawFailed(42)
        await waitUntil("提示关闭后继续显示客服页面") { sheet.presentedViewController == nil }
        XCTAssertTrue(root.presentedViewController === sheet)
        XCTAssertEqual(me.cs.sheet, request)
        me.cs.dismiss(request.serial)
        await waitUntil("客服页面可正常关闭") { root.presentedViewController == nil }
    }
}

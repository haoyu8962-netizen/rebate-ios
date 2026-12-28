@testable import Couli
import CouliNetwork
import DesignSystem
import MeCore
import Router
import SwiftUI
import UIKit
import Wallet
import WalletCore
import XCTest

/// BR-ID-05 细则「供应商拒绝时的返回」在换号 10003 面板的表现。真实换号页提交得到 10003 后打开面板，只换传输层与时钟。
/// 面板执行器与钱包共用：这里只约束 action = phone_change，其他 action 见 PhoneChangePanelScopeTests。
@MainActor
final class PhoneChangePanelResendTests: App13a2TestCase {
    private static let sentOK = code(0, #"{"resend_after_sec":60,"expires_in_sec":300}"#)
    private let probes = ProductVisualProbes()

    // MARK: - 旧码已作废

    func testSuccessfulResendDiscardsPreviousDigits() async throws {
        let opened = try await openPanel()
        defer { close(opened) }
        try await resend(opened, reply: Self.sentOK)
        let state = try XCTUnwrap(opened.panel.state)
        XCTAssertTrue(state.code.isEmpty, "新码已发出，旧五位不能与新码拼接")
        XCTAssertGreaterThan(state.resendLeftSec, 0)
        XCTAssertNil(state.error)
        try await enterNewCode(opened)
    }

    func testProviderTimeoutDiscardsPreviousDigitsAndAcceptsDeliveredCode() async throws {
        let opened = try await openPanel()
        defer { close(opened) }
        try await resend(opened, reply: Self.code(50401))
        let state = try XCTUnwrap(opened.panel.state)
        XCTAssertTrue(state.code.isEmpty, "50401 后旧码已作废")
        XCTAssertEqual(state.resendLeftSec, 0, "供应商超时不起重发倒计时")
        try await enterNewCode(opened)
    }

    /// 只看半屏上实际显示的文字，不限定提示放在哪个状态字段。
    func testProviderTimeoutShowsDeliveryUnknownOnSheet() async throws {
        let opened = try await openPanel(mounted: true)
        defer { close(opened) }
        await waitUntil("半屏没有呈现", timeout: 8) { self.probes["stepUp.title"] != nil }
        try await resend(opened, reply: Self.code(50401))
        await waitUntil("半屏应提示：若已收到短信，输入最新验证码") {
            self.sheetTexts.contains { $0.contains("最新验证码") }
        }
        let sent = AccountDraftTexts().text("step_up.sent")
        XCTAssertFalse(sent.isEmpty)
        XCTAssertFalse(sheetTexts.contains(sent), "送达未知，不能同时说已发送")
        XCTAssertFalse(sheetTexts.contains { $0.contains("出了点问题") }, "通用错误没有说明可以输入收到的码")
    }

    // MARK: - 旧码仍可能有效

    func testDisconnectedResendKeepsPreviousDigits() async throws {
        try await checkKeepsDigits(after: .disconnect)
    }

    func testFailedResendKeepsPreviousDigits() async throws {
        try await checkKeepsDigits(after: Self.code(50001))
    }

    private func checkKeepsDigits(after reply: WalletStubProtocol.Reply) async throws {
        let opened = try await openPanel()
        defer { close(opened) }
        try await resend(opened, reply: reply)
        let state = try XCTUnwrap(opened.panel.state)
        XCTAssertEqual(state.code, "12345", "旧码仍可能有效，不能抹掉")
        XCTAssertNotNil(state.error, "失败须有反馈")
        XCTAssertTrue(panelVerifies.isEmpty)
        try actions(opened).code("123456")
        try await verify(opened, expected: "123456")
    }
}

private extension PhoneChangePanelResendTests {
    struct Opened {
        let app: App13a2Fixture
        let clock: StepClock
        let page: PhoneChangeController
        let panel: StepUpController
    }

    var sheetTexts: [String] {
        probes.records.values.filter { $0.id.hasPrefix("stepUp.") }.map(\.text)
    }

    /// 第一次验证属于换号第 1 步，其余才是面板发出的。
    var panelVerifies: [WalletStubProtocol.Recorded] {
        Array(sent(Self.stepUpVerify).dropFirst())
    }

    func actions(_ opened: Opened) throws -> StepUpActions {
        try StepUpActions.make(opened.panel, XCTUnwrap(opened.panel.state))
    }

    func close(_ opened: Opened) {
        opened.page.leave()
        withExtendedLifetime(opened.app) {}
    }

    /// 走完第 1 步并提交，10003 打开面板，输入五位旧码。
    func openPanel(mounted: Bool = false) async throws -> Opened {
        script.on(Self.smsSend, Self.sentOK)
        script.on(Self.bindWrite, Self.code(10003), Self.code(0, "{}"))
        let app = fixture()
        let clock = StepClock()
        app.wallet.clock = { clock.now }
        app.bind.clock = { clock.now }
        let (_, page) = try await readyToSubmit(app)
        if mounted {
            let destination = try XCTUnwrap(app.router.path.last { $0.route == "Settings" })
            mount(MeRouteView(destination: destination).environmentObject(app.me))
            await settle()
        }
        await submit(page)
        let panel = try XCTUnwrap(page.stepUp)
        await waitUntil("10003 没有打开面板", timeout: 8) { panel.state?.phase == .ready }
        let opened = Opened(app: app, clock: clock, page: page, panel: panel)
        XCTAssertEqual(panel.state?.action, StepUpController.phoneChangeAction)
        try actions(opened).code("12345")
        XCTAssertEqual(panel.state?.code, "12345")
        return opened
    }

    func resend(_ opened: Opened, reply: WalletStubProtocol.Reply) async throws {
        let panel = opened.panel
        opened.clock.now += 61000
        await waitUntil("面板冷却未结束") { panel.state?.resendLeftSec == 0 }
        let before = stepSms.count
        script.on(Self.smsSend, reply)
        try actions(opened).resend()
        await waitUntil("面板重发未落定") { self.stepSms.count == before + 1 && panel.state?.phase == .ready }
        await panel.whenIdle()
        XCTAssertEqual(stepSms.last?.body, Self.oldBody)
    }

    /// 从空输入框逐步输入新码，验证后沿用原键继续换号。
    func enterNewCode(_ opened: Opened) async throws {
        let panel = opened.panel
        try actions(opened).code((panel.state?.code ?? "") + "6")
        XCTAssertEqual(panel.state?.code, "6")
        XCTAssertEqual(panel.state?.canVerify, false)
        try actions(opened).verify()
        await settle()
        XCTAssertTrue(panelVerifies.isEmpty, "只有新码第一位时不能验证")
        guard panelVerifies.isEmpty else { return }
        try actions(opened).code("678901")
        try await verify(opened, expected: "678901")
    }

    func verify(_ opened: Opened, expected: String) async throws {
        XCTAssertEqual(opened.panel.state?.canVerify, true)
        try actions(opened).verify()
        await waitUntil("验证后应继续完成换号") { opened.page.state.step == .done }
        XCTAssertEqual(panelVerifies.map { $0.json["code"] as? String }, [expected])
        XCTAssertEqual(binds.count, 2)
        XCTAssertEqual(Set(binds.map { $0.header(HeaderNames.idempotencyKey) }).count, 1, "沿用原键")
        XCTAssertEqual(binds.last?.header(HeaderNames.stepUpToken), Self.panelToken)
    }

    func mount(_ root: some View) {
        let content = NavigationStack { root }.environment(\.couliLayoutProbe, probes.probe)
        let host = UIHostingController(rootView: AnyView(content))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let frame = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        frame.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        frame.rootViewController = host
        frame.windowLevel = .alert + 1
        let hidden = (scene?.windows ?? []).filter { $0 !== frame && !$0.isHidden }
        hidden.forEach { $0.isHidden = true }
        frame.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        addTeardownBlock { @MainActor in
            frame.isHidden = true
            frame.rootViewController = nil
            hidden.forEach { $0.isHidden = false }
        }
    }
}

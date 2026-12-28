import CouliNetwork
import Foundation
import OrderCore
@testable import WalletCore
import XCTest

/// 换号面板的新旧验证码边界（BR-ID-05：新码生效即作废旧码；供应商超时按新码已生效处理）。
/// 1. 短信可能比发码结果先到：发码期间填入的全新六位是新码，结果返回时保留；在旧码上续写、删尾的仍是旧码，照旧清空。
/// 2. 同槽位没点重新获取的面板，旧码同样已作废，结果落定时清空；每个结果只清一次，不能清掉之后输入的新码。
@MainActor
final class PhoneChangePanelEarlyCodeTests: XCTestCase {
    private static let fresh = "678901"
    /// 新码已生效的两种结果。
    private static let issued = [("成功", StepUpPanelApi.smsOk), ("50401", failed(50401))]
    /// 新码没有生效或结果不明，旧码仍可能有效。
    private static let notIssued = [
        ("42901", failed(42901, kind: .disableWithToast, disableMillis: 30000)),
        ("50001", failed(50001)),
        ("断网", ApiResult.transportFailure(
            kind: "disconnect", httpStatus: nil, idempotencyKey: nil, pendingKeyUnknown: false
        )),
    ]

    private static func failed(
        _ code: Int, kind: ErrorEffectKind = .genericError, disableMillis: Int64? = nil
    ) -> ApiResult {
        .failure(
            code: code, msg: "", data: nil, traceId: "trace-0000-a1b2c3",
            effect: ErrorEffect(code: code, kind: kind, disableMillis: disableMillis), idempotencyKey: nil
        )
    }

    // MARK: - 发码期间填入的全新六位

    func testFirstSendKeepsCodeFilledBeforeResult() async throws {
        for (label, reply) in Self.issued {
            let scene = EarlyCodeScene()
            defer { scene.finish() }
            scene.api.holding = true
            let sender = scene.open()
            await scene.waitForHeldSend()
            try scene.type(Self.fresh, in: sender, during: .sending)
            await scene.release(reply)
            assertKept(sender, "\(label)：首次发码的面板")
        }
    }

    func testFirstSendKeepsCodeFilledInWaitingPanel() async throws {
        for (label, reply) in Self.issued {
            let scene = EarlyCodeScene()
            defer { scene.finish() }
            scene.api.holding = true
            let sender = scene.open()
            await scene.waitForHeldSend()
            let waiter = scene.open()
            try scene.type(Self.fresh, in: waiter, during: .sending)
            await scene.release(reply)
            assertKept(waiter, "\(label)：首次发码时等待的面板")
            XCTAssertEqual(sender.state?.code, "", "\(label)：输入不带到另一个面板")
            XCTAssertEqual(scene.sent, 1, "\(label)：两个面板只发一条")
        }
    }

    func testResendKeepsFreshCodeReplacingOldDigits() async throws {
        for (label, reply) in Self.issued {
            let scene = EarlyCodeScene()
            defer { scene.finish() }
            let (sender, _) = try await scene.openPair()
            try await scene.startResend(sender)
            try scene.type(Self.fresh, in: sender, during: .sending)
            await scene.release(reply)
            assertKept(sender, "\(label)：重发的面板")
        }
    }

    func testResendKeepsFreshCodeInWaitingPanel() async throws {
        for (label, reply) in Self.issued {
            let scene = EarlyCodeScene()
            defer { scene.finish() }
            let (sender, waiter) = try await scene.openPair()
            try await scene.startResend(sender, waiter: waiter)
            try scene.type(Self.fresh, in: waiter, during: .sending)
            await scene.release(reply)
            assertKept(waiter, "\(label)：重发时等待的面板")
            XCTAssertEqual(sender.state?.code, "", "\(label)：没有改填的面板仍清旧码")
        }
    }

    /// 续写后也是六位，不能只按长度认作新码。
    func testResendStillClearsEditedOldDigits() async throws {
        let edits = [("续写", "123456", "543216"), ("删尾", "1234", "5432")]
        for (label, reply) in Self.issued {
            for (edit, senderCode, waiterCode) in edits {
                let scene = EarlyCodeScene()
                defer { scene.finish() }
                let (sender, waiter) = try await scene.openPair()
                try await scene.startResend(sender, waiter: waiter)
                try scene.type(senderCode, in: sender, during: .sending)
                try scene.type(waiterCode, in: waiter, during: .sending)
                await scene.release(reply)
                for (name, panel) in [("重发的面板", sender), ("等待的面板", waiter)] {
                    XCTAssertEqual(panel.state?.phase, .ready, "\(label)、\(edit)：\(name)")
                    XCTAssertEqual(panel.state?.code, "", "\(label)、\(edit)：\(name)里仍是旧码")
                }
            }
        }
    }

    // MARK: - 没点重新获取的面板

    func testIssuedCodeClearsIdlePanel() async throws {
        for (label, reply) in Self.issued {
            let scene = EarlyCodeScene()
            defer { scene.finish() }
            let (sender, idle) = try await scene.openPair()
            try await scene.startResend(sender)
            XCTAssertEqual(idle.state?.code, EarlyCodeScene.oldCodes[1], "\(label)：结果没回来时旧码仍可能有效")
            await scene.release(reply)
            XCTAssertEqual(sender.state?.code, "", "\(label)：重发的面板")
            XCTAssertEqual(idle.state?.code, "", "\(label)：空闲面板的旧码已作废")
            XCTAssertEqual(idle.state?.phase, .ready, "\(label)：空闲面板仍可输入")
        }
    }

    /// 发起的面板已关闭，发出的码照样生效。
    func testIssuedCodeClearsIdlePanelAfterSenderCloses() async throws {
        for (label, reply) in Self.issued {
            let scene = EarlyCodeScene()
            defer { scene.finish() }
            let (sender, idle) = try await scene.openPair()
            try await scene.startResend(sender)
            try scene.close(sender)
            await scene.release(reply)
            XCTAssertNil(sender.state, "\(label)：已关闭的面板不重新出现")
            XCTAssertEqual(idle.state?.code, "", "\(label)：空闲面板的旧码已作废")
        }
    }

    func testRepeatedRestoreKeepsCodesEnteredAfterResult() async throws {
        for (label, reply) in Self.issued {
            let scene = EarlyCodeScene()
            defer { scene.finish() }
            let (sender, idle) = try await scene.openPair()
            try await scene.startResend(sender)
            await scene.release(reply)
            try scene.type(Self.fresh, in: sender, during: .ready)
            try scene.type("67890", in: idle, during: .ready)
            try await scene.replayRestore()
            if scene.remaining > 0 {
                // 冷却中点重新获取只恢复倒计时，不再发
                let before = scene.sent
                let state = try XCTUnwrap(idle.state)
                idle.resend(instance: state.instance)
                await panelWait("\(label)：应恢复倒计时") { (idle.state?.resendLeftSec ?? 0) > 0 }
                XCTAssertEqual(scene.sent, before, "\(label)：冷却中不再发")
            }
            await stepUpHolds("\(label)：恢复倒计时不能清掉之后输入的新码") {
                sender.state?.code == Self.fresh && idle.state?.code == "67890"
            }
        }
    }

    /// 结果落定之后才打开的面板只恢复倒计时，之前的结果与它无关。
    func testPanelOpenedDuringCooldownKeepsItsCode() async throws {
        let scene = EarlyCodeScene()
        defer { scene.finish() }
        let (sender, _) = try await scene.openPair()
        try await scene.startResend(sender)
        await scene.release(StepUpPanelApi.smsOk)
        let later = scene.open()
        await panelWait("应恢复倒计时") { (later.state?.resendLeftSec ?? 0) > 0 }
        try scene.type(Self.fresh, in: later, during: .ready)
        try await scene.replayRestore()
        await stepUpHolds("之前的结果不能清掉新面板的输入") { later.state?.code == Self.fresh }
    }

    func testFailuresKeepIdleAndEditedCodes() async throws {
        for (label, reply) in Self.notIssued {
            let scene = EarlyCodeScene()
            defer { scene.finish() }
            let (sender, idle) = try await scene.openPair()
            try await scene.startResend(sender)
            try scene.type("123456", in: sender, during: .sending)
            await scene.release(reply)
            await stepUpHolds("\(label)：旧码仍可能有效，两边都保留") {
                sender.state?.code == "123456" && idle.state?.code == EarlyCodeScene.oldCodes[1]
            }
            XCTAssertEqual(sender.state?.phase, .ready, label)
            XCTAssertNotNil(sender.state?.error, "\(label)：失败须有反馈")
        }
    }

    func testIssuedCodeLeavesClosedPanelAndOtherActionsUntouched() async throws {
        for (label, reply) in Self.issued {
            let scene = EarlyCodeScene()
            defer { scene.finish() }
            let others = ["withdraw", "payout_account_change", "account_deletion"].map { scene.open($0) }
            for other in others {
                await scene.opened(other)
                try scene.type("13579", in: other, during: .ready)
            }
            let (sender, closed) = try await scene.openPair()
            let before = others.map(\.state)
            try await scene.startResend(sender)
            try scene.close(closed)
            await scene.release(reply)
            await stepUpHolds("\(label)：已关闭的面板与其他 action 不变") {
                closed.state == nil && others.map(\.state) == before
            }
        }
    }

    // MARK: - 断言

    private func assertKept(
        _ panel: StepUpController, _ label: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(panel.state?.phase, .ready, label, file: file, line: line)
        XCTAssertEqual(panel.state?.code, Self.fresh, "\(label)：先到的新码不能清", file: file, line: line)
        XCTAssertEqual(panel.state?.canVerify, true, "\(label)：可直接验证", file: file, line: line)
    }
}

/// 同一会话依赖上的多个面板，发码可挂起。
@MainActor
private final class EarlyCodeScene {
    static let oldCodes = ["12345", "54321"]

    let env = StepUpPanelEnv()
    let api = HeldSmsApi()
    private let deps: WalletDeps
    private var panels: [StepUpController] = []

    init() {
        env.phone = "13800005678"
        deps = WalletDeps(
            api: api, env: env, gates: WalletGates(clock: { 1_760_000_000_000 }), cache: nil,
            mask: AmountMaskStore(), realname: nil, labor: nil
        )
    }

    private var slot: SmsDeadlines.Slot {
        .stepUp(account: "user-a", phone: "13800005678", action: StepUpController.phoneChangeAction)
    }

    var remaining: Int64 {
        deps.sms.remaining(slot, now: env.now)
    }

    var sent: Int {
        api.base.calls(StepUpController.sendOperation).count
    }

    func open(_ action: String = StepUpController.phoneChangeAction) -> StepUpController {
        let panel = StepUpController(deps: deps, alive: { true })
        panels.append(panel)
        panel.open(action: action, owner: env.owner, onToken: { _ in }, onClosed: {})
        return panel
    }

    /// 首次发码（或恢复倒计时）落定。
    func opened(_ panel: StepUpController) async {
        await panel.whenIdle()
        await panelWait("面板没有打开") { panel.state?.phase == .ready && (panel.state?.resendLeftSec ?? 0) > 0 }
    }

    /// 两个换号面板，各有五位旧码，冷却已结束。
    func openPair() async throws -> (StepUpController, StepUpController) {
        let pair = (open(), open())
        await opened(pair.0)
        await opened(pair.1)
        try type(Self.oldCodes[0], in: pair.0, during: .ready)
        try type(Self.oldCodes[1], in: pair.1, during: .ready)
        env.now += 61000
        await panelWait("面板冷却未结束") { self.panels.allSatisfy { $0.state?.resendLeftSec == 0 } }
        return pair
    }

    func type(_ code: String, in panel: StepUpController, during phase: StepUpUiState.Phase) throws {
        let state = try XCTUnwrap(panel.state)
        XCTAssertEqual(state.phase, phase)
        panel.onCodeChange(code, instance: state.instance)
        XCTAssertEqual(panel.state?.code, code)
    }

    /// 重发并挂起；`waiter` 随后也点重新获取，只等这一条。
    func startResend(_ sender: StepUpController, waiter: StepUpController? = nil) async throws {
        api.holding = true
        let before = sent
        for panel in [sender, waiter].compactMap(\.self) {
            let state = try XCTUnwrap(panel.state)
            panel.resend(instance: state.instance)
            XCTAssertEqual(panel.state?.phase, .sending)
        }
        await waitForHeldSend()
        XCTAssertEqual(sent, before + 1)
    }

    func waitForHeldSend() async {
        await panelWait("发码没有挂起") { self.api.held == 1 }
    }

    /// 放行挂起的发码，等所有面板处理完结果。
    func release(_ reply: ApiResult) async {
        api.holding = false
        api.release(reply)
        for panel in panels {
            await panel.whenIdle()
        }
        await panelWait("槽位没有释放") { !self.deps.sms.busy(self.slot) }
        await panelWait("面板没有结束等待") { self.panels.allSatisfy { $0.state?.phase != .sending } }
        await drain()
    }

    /// 不经新的换号发码，再触发几次共享状态通知：同一截止时间重写，以及另一个 action 的占用与释放。
    func replayRestore() async throws {
        for _ in 0..<2 {
            deps.sms.start(slot, deadline: env.now + remaining)
            await drain()
        }
        let other = open("withdraw")
        await opened(other)
        try close(other)
        await drain()
    }

    func close(_ panel: StepUpController) throws {
        let state = try XCTUnwrap(panel.state)
        panel.close(instance: state.instance)
        XCTAssertNil(panel.state)
    }

    func finish() {
        panels.forEach { $0.detach() }
        api.holding = false
        while api.held > 0 {
            api.release(.localReject(reason: LocalRejectReason.callCancelled))
        }
    }

    /// 让已排到主线程的后续任务先执行。
    private func drain() async {
        for _ in 0..<10 {
            await Task.yield()
        }
    }
}

/// 记录与缺省回答用 `StepUpPanelApi`；`holding` 时请求挂起，由测试放行。
private final class HeldSmsApi: WalletApi, @unchecked Sendable {
    let base = StepUpPanelApi()
    private let lock = NSLock()
    private var isHolding = false
    private var waiting: [CheckedContinuation<ApiResult, Never>] = []

    var holding: Bool {
        get { lock.withLock { isHolding } }
        set { lock.withLock { isHolding = newValue } }
    }

    var held: Int {
        lock.withLock { waiting.count }
    }

    func release(_ result: ApiResult) {
        let next = lock.withLock { waiting.isEmpty ? nil : waiting.removeFirst() }
        XCTAssertNotNil(next, "没有挂起的请求")
        next?.resume(returning: result)
    }

    func send(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, sendAllowed: @escaping @Sendable () -> Bool,
        expected: RequestOwnership?
    ) async -> ApiResult {
        let reply = await base.send(call, isValid: isValid, sendAllowed: sendAllowed, expected: expected)
        guard holding else { return reply }
        return await withCheckedContinuation { continuation in
            lock.withLock { waiting.append(continuation) }
        }
    }

    func confirmPending(operationId: String, stepUpToken: String?, target: PendingTarget) async -> ApiResult {
        await base.confirmPending(operationId: operationId, stepUpToken: stepUpToken, target: target)
    }

    func abandonPending(operationId: String, target: PendingTarget) async -> ApiResult {
        await base.abandonPending(operationId: operationId, target: target)
    }

    func pendingStatus(operationId: String) async -> PendingLookup {
        await base.pendingStatus(operationId: operationId)
    }

    func restorePending() async {}
}

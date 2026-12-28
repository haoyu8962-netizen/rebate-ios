import CouliNetwork
import Foundation
import OrderCore
@testable import WalletCore
import XCTest

/// 两个换号面板共用同一发码槽位时的重发（BR-ID-05 细则「供应商拒绝时的返回」）：只发一条，第二个面板等第一条的结果。
/// 成功、50401 都使旧码作废，两边都清；只有成功重新冷却。明确失败与断网时旧码仍可能有效，两边都保留。
@MainActor
final class PhoneChangePeerResendTests: XCTestCase {
    private static let otherActions = ["withdraw", "payout_account_change", "account_deletion"]
    private static let disconnect = ApiResult.transportFailure(
        kind: "disconnect", httpStatus: nil, idempotencyKey: nil, pendingKeyUnknown: false
    )

    private static func failed(
        _ code: Int, kind: ErrorEffectKind = .genericError, disableMillis: Int64? = nil
    ) -> ApiResult {
        .failure(
            code: code, msg: "", data: nil, traceId: "trace-0000-a1b2c3",
            effect: ErrorEffect(code: code, kind: kind, disableMillis: disableMillis), idempotencyKey: nil
        )
    }

    // MARK: - 旧码已作废

    func testSuccessClearsBothPanelsAndRestartsCooldown() async throws {
        let scene = PeerScene()
        defer { scene.finish() }
        try await scene.openPair()
        try await scene.resendTogether(reply: StepUpPanelApi.smsOk)
        await panelWait("成功后两个面板都应重新冷却") { scene.pair.allSatisfy { ($0.state?.resendLeftSec ?? 0) > 0 } }
        assertPair(scene, codes: ["", ""], cooling: true, "成功")
    }

    func testProviderTimeoutClearsBothPanelsWithoutCooldown() async throws {
        let scene = PeerScene()
        defer { scene.finish() }
        try await scene.openPair()
        try await scene.resendTogether(reply: Self.failed(50401))
        assertPair(scene, codes: ["", ""], cooling: false, "50401")
    }

    // MARK: - 旧码仍可能有效

    func testExplicitFailuresKeepBothPanels() async throws {
        try await checkKeeps(Self.failed(50001), "50001")
        try await checkKeeps(Self.failed(42901, kind: .disableWithToast, disableMillis: 30000), "42901")
    }

    func testDisconnectKeepsBothPanels() async throws {
        try await checkKeeps(Self.disconnect, "断网")
    }

    /// 上一轮的结果不能留到下一轮：先成功（或 50401），输入新码后再重发失败，新输入须保留。第二轮由另一个面板发起。
    func testEarlierOutcomeDoesNotClearDigitsInLaterFailedRound() async throws {
        for (label, first) in [("成功", StepUpPanelApi.smsOk), ("50401", Self.failed(50401))] {
            let scene = PeerScene()
            defer { scene.finish() }
            try await scene.openPair()
            try await scene.resendTogether(reply: first)
            try scene.type(PeerScene.laterCodes)
            try await scene.coolDown()
            try await scene.resendTogether(reply: Self.disconnect, leader: 1)
            assertPair(scene, codes: PeerScene.laterCodes, cooling: false, "\(label)之后断网")
        }
    }

    // MARK: - 其他 action 与会话

    func testOutcomeLeavesOtherActionsAndAccountsUntouched() async throws {
        for (label, reply) in [("成功", StepUpPanelApi.smsOk), ("50401", Self.failed(50401))] {
            let scene = PeerScene()
            defer { scene.finish() }
            let others = try await scene.openOthers(Self.otherActions)
            try await scene.openPair()
            let before = others.map(\.state)
            try await scene.resendTogether(reply: reply)
            XCTAssertEqual(others.map(\.state), before, "\(label)：其他 action 的面板不变")
            XCTAssertEqual(others.map { $0.state?.code }, Self.otherActions.map { _ in "13579" }, label)
            var slots = Self.otherActions.map { scene.slot(action: $0) }
            slots.append(scene.slot(account: "user-b"))
            for slot in slots {
                XCTAssertEqual(scene.remaining(slot), 0, "\(label)：\(slot.account) \(slot.action) 不应冷却")
                XCTAssertFalse(scene.deps.sms.busy(slot), "\(label)：\(slot.account) \(slot.action) 不应被占用")
            }
        }
    }

    /// 同一账号重新登录后槽位相同。旧会话的迟到结果不能清新会话的输入、结束它的等待或让它冷却。
    func testLateResultFromPreviousSessionLeavesNewPairUntouched() async throws {
        for (label, late) in [("成功", StepUpPanelApi.smsOk), ("50401", Self.failed(50401))] {
            let scene = PeerScene()
            defer { scene.finish() }
            try await scene.openPair()
            try await scene.startResend()
            let old = scene.pair
            scene.switchSession()
            try await scene.openPair()
            try await scene.startResend()
            XCTAssertEqual(scene.api.held, 2, "\(label)：新旧会话各有一条在途")

            scene.api.release(late)
            await old[0].whenIdle()
            await stepUpHolds("\(label)：旧结果不能改动新会话的面板") {
                scene.pair.map { $0.state?.code } == PeerScene.codes
                    && scene.pair.allSatisfy { $0.state?.phase == .sending && $0.state?.resendLeftSec == 0 }
            }
            XCTAssertTrue(old.allSatisfy { $0.state == nil }, "\(label)：旧面板不重新出现")
            XCTAssertTrue(scene.deps.sms.busy(scene.slot), "\(label)：新请求仍占着槽位")
            XCTAssertEqual(scene.remaining(scene.slot), 0, "\(label)：旧结果不写冷却")

            scene.api.release(Self.disconnect)
            await scene.landed()
            assertPair(scene, codes: PeerScene.codes, cooling: false, "\(label)迟到后新请求断网")
        }
    }

    // MARK: - 断言

    private func checkKeeps(_ reply: ApiResult, _ label: String) async throws {
        let scene = PeerScene()
        defer { scene.finish() }
        try await scene.openPair()
        try await scene.resendTogether(reply: reply)
        assertPair(scene, codes: PeerScene.codes, cooling: false, label)
        XCTAssertNotNil(scene.pair[0].state?.error, "\(label)：发起重发的面板须有反馈")
    }

    private func assertPair(
        _ scene: PeerScene, codes: [String], cooling: Bool, _ label: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for (index, panel) in scene.pair.enumerated() {
            let name = "\(label)：面板 \(index + 1)"
            XCTAssertEqual(panel.state?.phase, .ready, name, file: file, line: line)
            XCTAssertEqual(panel.state?.code, codes[index], name, file: file, line: line)
            XCTAssertEqual(panel.state?.resendLeftSec, cooling ? 60 : 0, name, file: file, line: line)
        }
        XCTAssertEqual(scene.remaining(scene.slot), cooling ? 60000 : 0, "\(label)：共享冷却", file: file, line: line)
        XCTAssertFalse(scene.deps.sms.busy(scene.slot), "\(label)：槽位应释放", file: file, line: line)
    }
}

/// 同一会话依赖上的一对换号面板，加上可挂起的发码。
@MainActor
private final class PeerScene {
    static let codes = ["12345", "54321"]
    static let laterCodes = ["67890", "09876"]

    let env = PeerSessionEnv()
    let api = PeerSmsApi()
    let deps: WalletDeps
    private(set) var pair: [StepUpController] = []
    private var opened: [StepUpController] = []

    init() {
        deps = WalletDeps(
            api: api, env: env, gates: WalletGates(clock: { 1_760_000_000_000 }), cache: nil,
            mask: AmountMaskStore(), realname: nil, labor: nil
        )
    }

    var slot: SmsDeadlines.Slot {
        slot()
    }

    func slot(account: String = "user-a", action: String = StepUpController.phoneChangeAction) -> SmsDeadlines.Slot {
        .stepUp(account: account, phone: PeerSessionEnv.phone, action: action)
    }

    func remaining(_ slot: SmsDeadlines.Slot) -> Int64 {
        deps.sms.remaining(slot, now: env.now)
    }

    /// 打开两个换号面板，各输入五位，等首次冷却结束。
    func openPair() async throws {
        pair = (0..<2).map { _ in .phoneChange(deps: deps, alive: { true }, scopeStill: nil) }
        opened += pair
        for panel in pair {
            panel.openPhoneChange(owner: env.current, onToken: { _ in }, onClosed: {})
            await settleOpen(panel)
        }
        try type(Self.codes)
        try await coolDown()
    }

    /// 其他 action 的面板，各输入五位。
    func openOthers(_ actions: [String]) async throws -> [StepUpController] {
        var panels: [StepUpController] = []
        for action in actions {
            let panel = StepUpController(deps: deps, alive: { true })
            opened.append(panel)
            panels.append(panel)
            panel.open(action: action, owner: env.current, onToken: { _ in }, onClosed: {})
            await settleOpen(panel)
            let state = try XCTUnwrap(panel.state)
            panel.onCodeChange("13579", instance: state.instance)
        }
        return panels
    }

    func type(_ codes: [String]) throws {
        for (panel, code) in zip(pair, codes) {
            let state = try XCTUnwrap(panel.state)
            panel.onCodeChange(code, instance: state.instance)
            XCTAssertEqual(panel.state?.code, code)
        }
    }

    /// 所有打开的面板都过冷却。
    func coolDown() async throws {
        env.now += 61000
        await panelWait("面板冷却未结束") { self.opened.allSatisfy { ($0.state?.resendLeftSec ?? 0) == 0 } }
        XCTAssertEqual(remaining(slot), 0)
    }

    /// 两边先后点重新获取，请求挂起：只新增一条，两边都在等。
    func startResend(leader: Int = 0) async throws {
        let before = smsCalls.count
        let heldBefore = api.held
        api.holding = true
        for panel in [pair[leader], pair[1 - leader]] {
            let state = try XCTUnwrap(panel.state)
            XCTAssertEqual(state.phase, .ready)
            panel.resend(instance: state.instance)
        }
        await panelWait("重发没有发出") { self.api.held == heldBefore + 1 }
        await stepUpHolds("第二个面板只等第一条，不再发") {
            self.smsCalls.count == before + 1 && self.pair.allSatisfy { $0.state?.phase == .sending }
        }
    }

    func resendTogether(reply: ApiResult, leader: Int = 0) async throws {
        try await startResend(leader: leader)
        let sent = smsCalls.count
        api.release(reply)
        await landed()
        XCTAssertEqual(smsCalls.count, sent, "结果回来后等待的面板不自动补发")
    }

    /// 两个面板都结束等待；再留几拍给随后的状态写入。
    func landed() async {
        for panel in pair {
            await panel.whenIdle()
        }
        await panelWait("两个面板都应结束等待") { self.pair.allSatisfy { $0.state?.phase == .ready } }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    /// 同一账号重新登录：收起旧面板，清空会话级共享状态，换上新身份。
    func switchSession() {
        pair.forEach { $0.detach() }
        env.current = PeerSessionEnv.owner(generation: 2)
        deps.settlement.sessionChanged()
        deps.gates.reset()
        deps.tokens.onSessionChanged()
        deps.sms.clear()
        api.holding = false
    }

    func finish() {
        opened.forEach { $0.detach() }
        api.holding = false
        while api.held > 0 {
            api.release(.localReject(reason: LocalRejectReason.callCancelled))
        }
    }

    private var smsCalls: [ApiCall] {
        api.base.calls(StepUpController.sendOperation)
    }

    private func settleOpen(_ panel: StepUpController) async {
        await panel.whenIdle()
        await panelWait("面板没有打开") { panel.state?.phase == .ready && (panel.state?.resendLeftSec ?? 0) > 0 }
    }
}

/// 记录与缺省回答用 `StepUpPanelApi`；`holding` 时请求挂起，由测试按先后放行。
private final class PeerSmsApi: WalletApi, @unchecked Sendable {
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

    /// 放行最早挂起的一条。
    func release(_ result: ApiResult) {
        let next: CheckedContinuation<ApiResult, Never>? = lock.withLock {
            waiting.isEmpty ? nil : waiting.removeFirst()
        }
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

/// 可换会话、可拨时钟的环境（`StepUpPanelEnv` 的身份固定，换不了会话）。
@MainActor
private final class PeerSessionEnv: WalletEnv {
    static let phone = "13800005678"
    var now: Int64 = 1_760_000_000_000
    var current = PeerSessionEnv.owner(generation: 1)
    let (appVersion, earningsSince) = ("1.0.0", String?.none)

    static func owner(generation: UInt64) -> WalletOwner {
        WalletOwner(
            account: "user-a", key: "user-a#\(generation)#0#0",
            request: RequestOwnership(account: "user-a", generation: generation, epoch: 0),
            loginEpoch: "login-\(generation)"
        )
    }

    func currentOwner() -> WalletOwner {
        current
    }

    func isCurrent(_ owner: WalletOwner) -> Bool {
        owner == current
    }

    func stepUpPhone(account _: String) -> String? {
        Self.phone
    }

    func nowMillis() -> Int64 {
        now
    }

    func displayNowMillis() -> Int64 {
        now
    }

    func configText(_: String) -> String? {
        nil
    }

    func helpLinks() -> [String: Any]? {
        nil
    }

    func earningsFlag() -> Bool? {
        nil
    }

    func replace(page _: UUID, route _: String, params _: [String: String]) -> Bool {
        false
    }

    func close(page _: UUID) -> Bool {
        false
    }

    func payoutSaved(page _: UUID) -> Bool {
        false
    }

    func copy(_: String) -> Bool {
        false
    }

    func open(_: String, params _: [String: String], from _: UUID?) {}
    func contactService(from _: String) {}
    func markWalletDirty(_: WalletOwner) {}
    func realnameChanged() {}
    func sensitiveOverlay(_: Bool) {}
}

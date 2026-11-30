import CouliNetwork
import Foundation
@testable import Trade
import TradeJump
import XCTest

/// 授权归属（D10-4007 F2、F3；不依赖 `requestCurrent`）：
/// - 购买页会话变化通知只在会话挂着时动作：bindings / auth-url 在途、AuthSheet 空闲都不动（`sessionOpen` 守卫）；
/// - 没接 `requestCurrent` 时退回比 `jumpOrigin`，不跳过；
/// - 归属只在某一次读取里失效（瞬时读失败）：结局是 `.abandoned`，不落到授权失败 / 首次被拦。
@MainActor
final class AuthSessionOwnershipTests: XCTestCase {
    private func makeRig(_ origin: Locked<String>) -> LaunchPermitPurchaseRig {
        let rig = LaunchPermitPurchaseRig()
        rig.controller.jumpOrigin = { origin.get() }
        return rig
    }

    // MARK: - 会话变化通知：只在会话挂着时动作（F3）

    func testSessionChangeDuringBindingsLeavesTheRequestAlone() async throws {
        let origin = Locked("A")
        let rig = makeRig(origin)
        await rig.tapUntilBindInFlight()
        origin.set("B")
        rig.controller.sessionChanged()
        await launchPermitDrain()
        XCTAssertEqual(rig.api.pendingCount(), 1, "在途 bindings 不被取消")
        let index = try XCTUnwrap(rig.api.index(of: TradeOperations.bindUnion))
        XCTAssertTrue(rig.api.isValid(index), "在途 bindings 不被作废")
        XCTAssertNil(rig.controller.state.toast, "不提示")
        XCTAssertEqual(rig.controller.state.dialog, .authSheet(platform: "taobao", busy: true), "弹层不动")
        XCTAssertEqual(rig.pendingKind, PurchasePendingKeys.kindAuth, "待办不动")
        rig.reply(TradeOperations.bindUnion, 0, LaunchPermitFixtures.bound())
        await eventually("返回后按既有口径作废") { rig.controller.state.dialog == nil }
        XCTAssertEqual(rig.opens.count, 1, "不自动 open")
    }

    /// 30104 恢复的 auth-url 在途：同样不动。
    func testSessionChangeDuringRecoveryAuthUrlLeavesTheRequestAlone() async {
        let origin = Locked("A")
        let rig = makeRig(origin)
        await rig.tapUntilBindInFlight()
        rig.reply(TradeOperations.bindUnion, 0, LaunchPermitFixtures.recoverable())
        await eventually { rig.api.calls(TradeOperations.getUnionAuthUrl).count == 1 }
        origin.set("B")
        rig.controller.sessionChanged()
        await launchPermitDrain()
        XCTAssertEqual(rig.api.pendingCount(), 1, "在途 auth-url 不被取消")
        XCTAssertNil(rig.controller.state.toast)
        XCTAssertEqual(rig.controller.state.dialog, .authSheet(platform: "taobao", busy: true))
        rig.reply(TradeOperations.getUnionAuthUrl, 0, TradeFixtures.ok(LaunchPermitFixtures.authData("st2")))
        await launchPermitDrain()
        XCTAssertEqual(rig.web.states, ["st1"], "归属已变：不再拉起")
    }

    func testSessionChangeWithIdleSheetLeavesItAlone() async {
        let origin = Locked("A")
        let rig = makeRig(origin)
        await rig.openAuthSheet()
        origin.set("B")
        rig.controller.sessionChanged()
        await launchPermitDrain()
        XCTAssertEqual(rig.controller.state.dialog, LaunchPermitPurchaseRig.idleSheet, "空闲弹层不动")
        XCTAssertEqual(rig.pendingKind, PurchasePendingKeys.kindAuth, "待办不动")
        XCTAssertNil(rig.controller.state.toast)
    }

    // MARK: - 没接 requestCurrent：退回比来源（F2）

    func testWithoutRequestCurrentChangedOriginCancelsTheSession() async {
        let origin = Locked("A")
        let rig = makeRig(origin)
        await rig.tapUntilSessionHanging()
        origin.set("B")
        rig.controller.sessionChanged()
        await launchPermitDrain()
        XCTAssertEqual(rig.web.cancelled, [0], "来源变了：会话 cancel 恰 1 次")
        XCTAssertNil(rig.controller.state.dialog, "弹层收起")
        XCTAssertNil(rig.pending.peek(), "本页待办删除")
        XCTAssertEqual(rig.controller.state.toast?.key, PurchaseTextKeys.jumpExpired)
        XCTAssertEqual(rig.binds.count, 0)
        rig.web.release()
    }

    func testWithoutRequestCurrentSameOriginKeepsTheSession() async {
        let rig = makeRig(Locked("A"))
        await rig.tapUntilSessionHanging()
        rig.controller.sessionChanged()
        await launchPermitDrain()
        XCTAssertEqual(rig.web.cancelled, [])
        XCTAssertTrue(rig.web.finish(0, LaunchPermitFixtures.credential))
        await eventually { rig.binds.count == 1 }
    }

    // MARK: - 归属只在某一次读取里失效（F2）

    /// 某一刻已发生的外部动作。
    private struct Done: Hashable {
        let launches: Int
        let binds: Int
        let authUrls: Int
    }

    private struct FlowRun {
        let outcome: String
        /// 每次核归属的那一刻已发生的动作（按读取次序）。
        let atReads: [Done]
        /// 流程结束、收敛之后的动作。
        let end: Done
    }

    private func name(_ outcome: TaobaoAuthOutcome) -> String {
        switch outcome {
        case .bound: "bound"
        case .cancelled: "cancelled"
        case .failed: "failed"
        case .requestFailed: "requestFailed"
        case .launchBlocked: "launchBlocked"
        case .abandoned: "abandoned"
        }
    }

    /// 第一次 bindings 回 30104（恢复一次），第二次绑定成功；auth-url 立即给新的授权上下文。
    private func answerRecoverOnce(_ api: FakeTradeApi) {
        let binds = Locked(0)
        let fallback = api.auto
        api.auto = { call in
            switch call.operationId {
            case TradeOperations.bindUnion:
                binds.set(binds.get() + 1)
                return binds.get() == 1 ? LaunchPermitFixtures.recoverable() : LaunchPermitFixtures.bound()
            case TradeOperations.getUnionAuthUrl:
                return TradeFixtures.ok(LaunchPermitFixtures.authData("st2"))
            default:
                return fallback?(call)
            }
        }
    }

    /// 跑一遍「拉起 → 30104 → 再拉起 → 绑定」；第 `failing` 次核归属读成失效，只这一次。
    private func runFlow(failing: Int) async -> FlowRun {
        let api = FakeTradeApi()
        answerRecoverOnce(api)
        let web = LaunchPermitWebCode()
        web.scripted = [LaunchPermitFixtures.credential, LaunchPermitFixtures.credential]
        let atReads = Locked<[Done]>([])
        let done: @MainActor () -> Done = {
            Done(
                launches: web.states.count, binds: api.calls(TradeOperations.bindUnion).count,
                authUrls: api.calls(TradeOperations.getUnionAuthUrl).count
            )
        }
        let flow = TaobaoAuthFlow(
            calls: TradeCalls(api: api), group: "g", webCode: web, baichuan: UnavailableBaichuan(),
            keyGenerator: { UUID().uuidString },
            alive: {
                atReads.set(atReads.get() + [done()])
                return atReads.get().count != failing
            },
            installed: { _ in "unknown" }, launchAllowed: { true }, relaunchAllowed: { true }
        )
        let outcome = await flow.run(platform: "taobao", initial: LaunchPermitFixtures.authData("st1"))
        for _ in 0..<10 {
            await Task.yield()
        }
        return FlowRun(outcome: name(outcome), atReads: atReads.get(), end: done())
    }

    /// flow：不论哪一次核归属读成失效（含会话任务里那一次，首次与恢复后），结局都是 abandoned，且停在原地——拉起、bindings、auth-url
    /// 的次数就是不失效那一遍走到这次读取时的次数（不再多做一步）。每两个动作之间都核过归属：拉起返回后、交凭证之前也要有一次。
    func testFlowAbandonsWhicheverOwnershipReadFails() async {
        let clean = await runFlow(failing: 0)
        XCTAssertEqual(clean.outcome, "bound", "前提：不失效时绑定成功")
        XCTAssertEqual(clean.end, Done(launches: 2, binds: 2, authUrls: 1), "前提：拉起 → 30104 → 再拉起 → 绑定")
        let stages = [
            (Done(launches: 0, binds: 0, authUrls: 0), "首次拉起之前"),
            (Done(launches: 1, binds: 0, authUrls: 0), "首次拉起返回、交凭证之前"),
            (Done(launches: 1, binds: 1, authUrls: 0), "bindings 返回、取 auth-url 之前"),
            (Done(launches: 1, binds: 1, authUrls: 1), "auth-url 返回、再次拉起之前"),
            (Done(launches: 2, binds: 1, authUrls: 1), "再次拉起返回、交凭证之前"),
            (Done(launches: 2, binds: 2, authUrls: 1), "第二次 bindings 返回"),
        ]
        for (stage, why) in stages {
            XCTAssertTrue(clean.atReads.contains(stage), "\(why)核过归属")
        }
        for (index, before) in clean.atReads.enumerated() {
            let why = "第 \(index + 1) / \(clean.atReads.count) 次核归属失效"
            let run = await runFlow(failing: index + 1)
            XCTAssertEqual(run.outcome, "abandoned", why)
            XCTAssertEqual(run.end, before, "\(why)：停在原地")
        }
    }

    private struct PageRun {
        let dialog: PurchaseDialog?
        let reads: Int
        let opens: Int
        let launches: Int
        let pendingKind: String?
        let toast: String?
    }

    private func runPage(failing: Int) async -> PageRun {
        let rig = LaunchPermitPurchaseRig()
        answerRecoverOnce(rig.api)
        rig.web.scripted = [LaunchPermitFixtures.credential, LaunchPermitFixtures.credential]
        let armed = Locked(false)
        let reads = Locked(0)
        rig.controller.jumpOrigin = {
            guard armed.get() else { return "A" }
            reads.set(reads.get() + 1)
            return reads.get() == failing ? "unreadable" : "A"
        }
        await rig.openAuthSheet()
        armed.set(true)
        rig.controller.authorize()
        await launchPermitDrain()
        await launchPermitDrain()
        return PageRun(
            dialog: rig.controller.state.dialog, reads: reads.get(), opens: rig.opens.count,
            launches: rig.web.states.count, pendingKind: rig.pendingKind, toast: rig.controller.state.toast?.key
        )
    }

    /// 购买页：来源在任何一次读取里瞬时读错，都不落到授权失败，AuthSheet 也不停在 busy（D10-4009）。
    /// 读错落在 flow 的核归属上（随后 authCurrent 读成功）→ 弹层回到可点、待办保留、不提示；
    /// 落在 `authorize` / authCurrent 自己的核对上 → 仍按来源失效收起、提示重新点购买。
    func testPurchaseNeverFailsAuthOnTransientOriginRead() async {
        let clean = await runPage(failing: 0)
        XCTAssertEqual(clean.opens, 2, "前提：不失效时授权后自动 open")
        XCTAssertEqual(clean.launches, 2, "前提：恢复后又拉起一次")
        var reclickableAfterLaunches: Set<Int> = []
        var dropped = 0
        for failing in 1...max(clean.reads, 1) {
            let why = "第 \(failing) / \(clean.reads) 次来源读错"
            let run = await runPage(failing: failing)
            XCTAssertNotEqual(run.dialog, LaunchPermitPurchaseRig.failed, "\(why)：不按授权失败")
            XCTAssertNotEqual(run.dialog, .authSheet(platform: "taobao", busy: true), "\(why)：不停在 busy")
            if run.dialog == LaunchPermitPurchaseRig.idleSheet {
                reclickableAfterLaunches.insert(run.launches)
                XCTAssertEqual(run.pendingKind, PurchasePendingKeys.kindAuth, "\(why)：弹层可点时待办保留")
                XCTAssertNil(run.toast, "\(why)：弹层可点时不提示")
                XCTAssertEqual(run.opens, 1, "\(why)：不自动 open")
            } else if run.toast == PurchaseTextKeys.jumpExpired {
                dropped += 1
                XCTAssertNil(run.dialog, "\(why)：来源失效即收起")
                XCTAssertNil(run.pendingKind, "\(why)：来源失效删待办")
            }
        }
        XCTAssertTrue(
            reclickableAfterLaunches.isSuperset(of: [0, 1, 2]),
            "没拉起 / 首次拉起后 / 恢复再拉起后都有回到可点的：\(reclickableAfterLaunches)"
        )
        XCTAssertGreaterThanOrEqual(dropped, 2, "authorize 与 authCurrent 自己读错：仍按来源失效处理")
    }
}

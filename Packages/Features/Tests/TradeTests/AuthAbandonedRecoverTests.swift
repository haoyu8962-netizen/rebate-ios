import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// 购买页授权流程 `.abandoned`、随后 authCurrent 读成功（D10-4009）：凭据只有一次读失败让 flow 的核归属为假——照首次被拦处理，
/// AuthSheet 正 busy 才改回可点，待办不动、不提示，用户再点能重新拉起。
@MainActor
final class AuthAbandonedRecoverTests: XCTestCase {
    /// 读失败落在哪一次核归属上。
    private enum Point: CaseIterable {
        /// 拉起之前的第一次（首次：授权尝试开头；恢复后：auth-url 刚回来）。
        case attempt
        /// 会话任务里、贴着拉起那一次。
        case sessionTask
    }

    /// 下一次来源读取读错，只这一次。
    private final class OneShotOrigin: Sendable {
        private let failNext = Locked(false)

        func fail() {
            failNext.set(true)
        }

        func read() -> String {
            guard failNext.get() else { return "A" }
            failNext.set(false)
            return "unreadable"
        }

        var consumed: Bool {
            !failNext.get()
        }
    }

    private func makeRig(_ origin: OneShotOrigin) -> LaunchPermitPurchaseRig {
        let rig = LaunchPermitPurchaseRig()
        rig.controller.jumpOrigin = { origin.read() }
        return rig
    }

    /// 装上读失败。`attempt`：立即——flow 的下一次读取就是它；`sessionTask`：等 flow 选方式时（之前那几次已经过了）。
    private func arm(_ origin: OneShotOrigin, _ point: Point, _ rig: LaunchPermitPurchaseRig) {
        switch point {
        case .attempt: origin.fail()
        case .sessionTask: rig.web.onFirstAvailable = { origin.fail() }
        }
    }

    /// 弹层回到可点、待办仍在、不提示；成立才返回 true。
    private func assertReclickable(
        _ rig: LaunchPermitPurchaseRig, _ origin: OneShotOrigin, launches: [String], binds: Int, _ why: String
    ) -> Bool {
        XCTAssertNil(rig.web.onFirstAvailable, "\(why)：前提：已走到选方式")
        XCTAssertTrue(origin.consumed, "\(why)：前提：读失败已发生")
        XCTAssertEqual(rig.controller.state.dialog, LaunchPermitPurchaseRig.idleSheet, "\(why)：AuthSheet 回到可点")
        XCTAssertEqual(rig.pendingKind, PurchasePendingKeys.kindAuth, "\(why)：待办仍在")
        XCTAssertNil(rig.controller.state.toast, "\(why)：不提示")
        XCTAssertEqual(rig.web.states, launches, "\(why)：没有（再）拉起")
        XCTAssertEqual(rig.binds.count, binds, "\(why)：bindings 不再发")
        XCTAssertEqual(rig.opens.count, 1, "\(why)：不自动 open")
        return rig.controller.state.dialog == LaunchPermitPurchaseRig.idleSheet
    }

    /// 再点一次：重新拉起，授权完成后自动 open。
    private func assertTapLaunchesAgain(_ rig: LaunchPermitPurchaseRig, _ why: String) async {
        let (launches, binds) = (rig.web.states.count, rig.binds.count)
        rig.controller.authorize()
        await eventually("\(why)：再点重新拉起") { rig.web.hanging == 1 }
        XCTAssertEqual(rig.web.states.count, launches + 1, "\(why)：只拉起一次")
        rig.web.finish(launches, LaunchPermitFixtures.credential)
        await eventually("\(why)：提交凭证") { rig.binds.count == binds + 1 }
        rig.reply(TradeOperations.bindUnion, binds, LaunchPermitFixtures.bound())
        await eventually("\(why)：自动 open") { rig.opens.count == 2 }
        XCTAssertNil(rig.pending.peek(), "\(why)：待办已消费")
    }

    /// 首次拉起前。
    func testFirstLaunchAbandonedByOneUnreadableOwnershipIsReclickable() async {
        for point in Point.allCases {
            let why = "首次 · \(point)"
            let origin = OneShotOrigin()
            let rig = makeRig(origin)
            await rig.openAuthSheet()
            rig.controller.authorize()
            arm(origin, point, rig)
            await launchPermitDrain()
            if assertReclickable(rig, origin, launches: [], binds: 0, why) {
                await assertTapLaunchesAgain(rig, why)
            }
            rig.web.release()
        }
    }

    /// 30104 恢复后再次拉起前。
    func testRelaunchAbandonedByOneUnreadableOwnershipIsReclickable() async {
        for point in Point.allCases {
            let why = "恢复后 · \(point)"
            let origin = OneShotOrigin()
            let rig = makeRig(origin)
            await rig.tapUntilBindInFlight()
            rig.reply(TradeOperations.bindUnion, 0, LaunchPermitFixtures.recoverable())
            await eventually { rig.api.calls(TradeOperations.getUnionAuthUrl).count == 1 }
            arm(origin, point, rig)
            rig.reply(TradeOperations.getUnionAuthUrl, 0, TradeFixtures.ok(LaunchPermitFixtures.authData("st2")))
            await launchPermitDrain()
            if assertReclickable(rig, origin, launches: ["st1"], binds: 1, why) {
                await assertTapLaunchesAgain(rig, why)
            }
            rig.web.release()
        }
    }

    /// 第 `nth` 次 bindings 已发出、且是此刻唯一在途的请求；请求体按给定 state / code。
    private func assertOnlyBindInFlight(
        _ rig: LaunchPermitPurchaseRig, nth: Int, state: String, code: String, _ why: String
    ) async {
        await eventually("\(why)：bindings 已发出") { rig.binds.count == nth + 1 }
        await eventually("\(why)：bindings 在途") { rig.api.pendingCount() == 1 }
        guard let body = rig.binds.last.map(TradeFixtures.body) else { return }
        XCTAssertEqual(body["state"] as? String, state, why)
        XCTAssertEqual(body["code"] as? String, code, why)
    }

    /// bindings 已发、服务端已绑上，返回后核归属恰一次读失败、随后 authCurrent 读成功：结果被丢，弹层回到可点。再点用原 state
    /// 重新授权，服务端按 state 已用过回 30104（契约：不带 reason）→ 取新 state、再授权 → 绑定，自动 open 恰一次。
    /// 每次绑定尝试新幂等键；任何时刻只有一个 bindings 在途。
    func testDroppedBindResultThenTapAgainRecoversWithNewStateAndOpensOnce() async {
        let origin = OneShotOrigin()
        let rig = makeRig(origin)
        await rig.tapUntilBindInFlight()
        await assertOnlyBindInFlight(rig, nth: 0, state: "st1", code: "code-1", "首次")
        origin.fail()
        rig.reply(TradeOperations.bindUnion, 0, LaunchPermitFixtures.bound())
        await launchPermitDrain()
        XCTAssertEqual(rig.api.pendingCount(), 0, "旧流程已结束，没有在途请求")
        guard assertReclickable(rig, origin, launches: ["st1"], binds: 1, "结果被丢") else {
            rig.web.release()
            return
        }

        rig.controller.authorize()
        await eventually("再点重新拉起") { rig.web.hanging == 1 }
        rig.web.finish(1, .credential(.webCode("code-2")))
        await assertOnlyBindInFlight(rig, nth: 1, state: "st1", code: "code-2", "再点")
        rig.reply(TradeOperations.bindUnion, 1, TradeFixtures.fail(30104))
        await eventually("取新的授权上下文") { rig.api.calls(TradeOperations.getUnionAuthUrl).count == 1 }
        rig.reply(TradeOperations.getUnionAuthUrl, 0, TradeFixtures.ok(LaunchPermitFixtures.authData("st2")))
        await eventually("按新 state 再拉起") { rig.web.hanging == 1 }
        XCTAssertEqual(rig.web.states, ["st1", "st1", "st2"])
        rig.web.finish(2, .credential(.webCode("code-3")))
        await assertOnlyBindInFlight(rig, nth: 2, state: "st2", code: "code-3", "恢复后")
        rig.reply(TradeOperations.bindUnion, 2, LaunchPermitFixtures.bound())
        await eventually("自动 open") { rig.opens.count == 2 }
        await launchPermitDrain()

        XCTAssertEqual(rig.opens.count, 2, "自动 open 恰一次")
        XCTAssertEqual(rig.binds.count, 3)
        XCTAssertEqual(rig.api.calls(TradeOperations.getUnionAuthUrl).count, 1)
        XCTAssertEqual(rig.web.states.count, 3)
        XCTAssertNil(rig.pending.peek(), "待办已消费")
        let keys = (rig.binds + rig.opens).map(\.idempotencyKey)
        XCTAssertFalse(keys.contains(nil), "bindings 与 open 都带幂等键")
        XCTAssertEqual(Set(keys).count, 5, "幂等键不复用：3 次 bindings、2 次 open")
    }

    /// 对照：来源真的变了（流程 abandoned，authCurrent 也不过）→ 仍按来源失效：收起、删待办、提示，不回到可点。
    func testAbandonedWithChangedOriginStillDropsTheAuth() async {
        let origin = OneShotOrigin()
        let rig = makeRig(origin)
        await rig.tapUntilSessionHanging()
        rig.controller.jumpOrigin = { "B" }
        rig.web.finish(0, LaunchPermitFixtures.credential)
        await launchPermitDrain()
        XCTAssertNil(rig.controller.state.dialog, "收起")
        XCTAssertNil(rig.pending.peek(), "删待办")
        XCTAssertEqual(rig.controller.state.toast?.key, PurchaseTextKeys.jumpExpired)
        XCTAssertEqual(rig.binds.count, 0, "来源已变：拿到的凭证不提交")
        XCTAssertEqual(rig.web.cancelled, [], "会话已结束，没有可收的")
    }
}

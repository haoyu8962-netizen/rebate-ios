import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// FU-IOS-TB-AUTH-LAUNCH-PERMIT P1 购买页（D10-3931 ①、②）：TaobaoAuthFlow 的 `launchAllowed`（必传，D10-4000）与授权管理页同口径。
/// 首次被拦不是授权失败：拉起 0 次、AuthSheet 回到可点、待办保留、不带 auth_failed、不提示；恢复后再拉起被拦维持 `.failed`（P3 现状）。
///
/// 「点了之后、拉起之前进后台」由现有入口造出：`authorize` 同步返回、授权任务还没开始时同步调 `onBackground`。
@MainActor
final class AuthLaunchPermitPurchaseTests: XCTestCase {
    /// 首次拉起被拦之后页面的样子。
    private func assertBlockedQuietly(_ rig: LaunchPermitPurchaseRig, _ why: String) {
        XCTAssertEqual(rig.web.states, [], "\(why)：拉起 0 次")
        XCTAssertEqual(rig.controller.state.dialog, LaunchPermitPurchaseRig.idleSheet, "\(why)：AuthSheet 回到可点")
        XCTAssertEqual(rig.pendingKind, PurchasePendingKeys.kindAuth, "\(why)：授权待办保留")
        XCTAssertNil(rig.controller.state.toast, "\(why)：不提示")
        XCTAssertEqual(rig.binds.count, 0, "\(why)：bindings 0 次")
        XCTAssertEqual(rig.opens.count, 1, "\(why)：不自动 open")
        XCTAssertEqual(rig.api.calls(TradeOperations.getUnionAuthUrl).count, 0, "\(why)：不重取授权上下文")
    }

    // MARK: - 首次拉起

    /// 首次拉起前进了后台（许可已撤、不在前台）。
    func testFirstLaunchInBackgroundIsBlockedQuietly() async {
        let rig = LaunchPermitPurchaseRig()
        await rig.openAuthSheet()
        rig.controller.authorize()
        rig.controller.onBackground()
        await launchPermitDrain()
        assertBlockedQuietly(rig, "不在前台")
        rig.web.release()
    }

    /// 首次拉起前进过后台又回来（此刻在前台，许可已撤）。
    func testFirstLaunchWithRevokedPermitIsBlockedQuietly() async {
        let rig = LaunchPermitPurchaseRig()
        await rig.openAuthSheet()
        rig.controller.authorize()
        rig.controller.onBackground()
        rig.controller.onForeground()
        await launchPermitDrain()
        assertBlockedQuietly(rig, "许可已撤")
        rig.web.release()
    }

    /// 后台里被拦之后回前台：不自动补拉。
    func testBlockedFirstLaunchIsNotResumedOnForeground() async {
        let rig = LaunchPermitPurchaseRig()
        await rig.openAuthSheet()
        rig.controller.authorize()
        rig.controller.onBackground()
        await launchPermitDrain()
        rig.controller.onForeground()
        await launchPermitDrain()
        assertBlockedQuietly(rig, "回前台不补拉")
        rig.web.release()
    }

    /// 对照：前台且许可在 → 照常拉起 1 次，授权后自动 open 一次。
    func testForegroundWithPermitLaunchesAndResumes() async {
        let rig = LaunchPermitPurchaseRig()
        await rig.tapUntilSessionHanging()
        XCTAssertEqual(rig.web.states, ["st1"])
        XCTAssertEqual(rig.controller.state.dialog, .authSheet(platform: "taobao", busy: true))
        rig.web.finish(0, LaunchPermitFixtures.credential)
        await eventually { rig.binds.count == 1 }
        rig.reply(TradeOperations.bindUnion, 0, LaunchPermitFixtures.bound())
        await eventually { rig.opens.count == 2 }
        XCTAssertEqual(rig.web.states, ["st1"], "只拉起一次")
        XCTAssertNil(rig.pending.peek(), "待办已消费")
    }

    /// 被拦之后用户再点【去授权】：照常拉起 1 次，完成后自动 open（待办没有因被拦丢掉）。
    func testTapAgainAfterBlockedLaunchesAndResumes() async {
        let rig = LaunchPermitPurchaseRig()
        await rig.openAuthSheet()
        rig.controller.authorize()
        rig.controller.onBackground()
        await launchPermitDrain()
        XCTAssertEqual(rig.web.states, [], "被拦：拉起 0 次")
        XCTAssertEqual(rig.controller.state.dialog, LaunchPermitPurchaseRig.idleSheet)
        guard rig.web.states.isEmpty, rig.controller.state.dialog == LaunchPermitPurchaseRig.idleSheet else {
            rig.web.release()
            return
        }
        rig.controller.onForeground()
        rig.controller.authorize()
        await eventually { rig.web.hanging == 1 }
        XCTAssertEqual(rig.web.states, ["st1"], "只按再点这一次拉起")
        rig.web.finish(0, LaunchPermitFixtures.credential)
        await eventually { rig.binds.count == 1 }
        rig.reply(TradeOperations.bindUnion, 0, LaunchPermitFixtures.bound())
        await eventually { rig.opens.count == 2 }
        XCTAssertNil(rig.pending.peek(), "待办已消费")
    }

    /// 被拦之后用户关掉 AuthSheet 选无返利：原因是用户放弃（auth_declined），不是 auth_failed。
    func testBlockedThenDismissedIsDeclinedNotFailed() async {
        let rig = LaunchPermitPurchaseRig()
        await rig.openAuthSheet()
        rig.controller.authorize()
        rig.controller.onBackground()
        rig.controller.onForeground()
        await launchPermitDrain()
        rig.controller.dismissDialog()
        XCTAssertEqual(rig.controller.state.dialog, LaunchPermitPurchaseRig.declined, "AuthSheet 可点，所以关得掉")
        XCTAssertNil(rig.pending.peek(), "用户关闭授权才删待办")
        let reason = await rig.noRebateReasonAfterBuying()
        XCTAssertEqual(reason, "auth_declined", "不带 auth_failed")
        rig.web.release()
    }

    // MARK: - 接线：传给 flow 的是「前台 + 许可」两半（D10-4000）

    /// 两半各自单独失效都要拦下：点了之后进后台再回来 = 只缺许可；在后台里点【去授权】= 有许可、只缺前台。
    func testLaunchPredicateNeedsBothForegroundAndPermit() async {
        let noPermit = LaunchPermitPurchaseRig()
        await noPermit.openAuthSheet()
        noPermit.controller.authorize()
        noPermit.controller.onBackground()
        noPermit.controller.onForeground()
        XCTAssertTrue(noPermit.controller.foreground, "前提：在前台")
        XCTAssertFalse(noPermit.controller.authPermit, "前提：只缺许可")
        await launchPermitDrain()
        assertBlockedQuietly(noPermit, "在前台、只缺许可")
        noPermit.web.release()

        let notForeground = LaunchPermitPurchaseRig()
        await notForeground.openAuthSheet()
        notForeground.controller.onBackground()
        notForeground.controller.authorize()
        XCTAssertFalse(notForeground.controller.foreground, "前提：只缺前台")
        XCTAssertTrue(notForeground.controller.authPermit, "前提：许可已发")
        XCTAssertEqual(
            notForeground.controller.state.dialog, .authSheet(platform: "taobao", busy: true), "前提：这一下点击已受理"
        )
        await launchPermitDrain()
        assertBlockedQuietly(notForeground, "有许可、只缺前台")
        notForeground.web.release()

        let both = LaunchPermitPurchaseRig()
        await both.tapUntilSessionHanging()
        XCTAssertEqual(both.web.states, ["st1"], "对照：两半都在")
        both.web.release()
    }

    // MARK: - 会话任务排入之后、真正拉起之前的窗口（D10-4007 F1）

    /// 在窗口里执行 `action`：紧跟 `authorize()` 排入——主线程按序执行 flow 任务（排入会话任务）→ 它 → 会话任务。
    private func runInLaunchWindow(
        _ rig: LaunchPermitPurchaseRig, _ action: @escaping @MainActor (OpenPurchaseController) -> Void
    ) async {
        await rig.openAuthSheet()
        rig.controller.authorize()
        let ran = Locked(false)
        Task { @MainActor in
            XCTAssertGreaterThanOrEqual(rig.web.availableReads, 2, "前提：flow 已选完方式、会话任务已排入")
            XCTAssertEqual(rig.web.states, [], "前提：还没拉起")
            action(rig.controller)
            ran.set(true)
        }
        await eventually("前提：窗口里的动作已执行") { ran.get() }
        await launchPermitDrain()
    }

    /// 只有会话任务里、贴着拉起的那一处核对拦得住：删掉它（或挪到排任务之前）必须红。
    func testBackgroundInsideLaunchWindowDoesNotLaunch() async {
        for returning in [false, true] {
            let rig = LaunchPermitPurchaseRig()
            await runInLaunchWindow(rig) { controller in
                controller.onBackground()
                if returning {
                    controller.onForeground()
                }
            }
            assertBlockedQuietly(rig, returning ? "窗口里进后台又回来" : "窗口里进后台")
            rig.web.release()
        }
    }

    func testLeaveInsideLaunchWindowDoesNotLaunch() async {
        let rig = LaunchPermitPurchaseRig()
        await runInLaunchWindow(rig) { $0.leave() }
        XCTAssertEqual(rig.web.states, [], "窗口里离页：拉起 0 次")
        XCTAssertEqual(rig.binds.count, 0)
        XCTAssertNotEqual(rig.controller.state.dialog, LaunchPermitPurchaseRig.failed)
        rig.web.release()
    }

    // MARK: - 恢复后再拉起（P3 现状）

    /// bindings 在途时进后台 → 30104 → 重新取授权上下文 → 许可已撤，不再拉起，维持授权失败（删待办、带 auth_failed）。
    func testBlockedRelaunchAfterRecoveryStaysFailed() async {
        let rig = LaunchPermitPurchaseRig()
        await rig.tapUntilBindInFlight()
        rig.controller.onBackground()
        rig.reply(TradeOperations.bindUnion, 0, LaunchPermitFixtures.recoverable())
        await eventually { rig.api.calls(TradeOperations.getUnionAuthUrl).count == 1 }
        rig.reply(
            TradeOperations.getUnionAuthUrl, 0, TradeFixtures.ok(LaunchPermitFixtures.authData("st2"))
        )
        await eventually { rig.controller.state.dialog == LaunchPermitPurchaseRig.failed }
        XCTAssertEqual(rig.web.states, ["st1"], "不自动再拉起")
        XCTAssertNil(rig.pending.peek(), "按授权失败删待办")
        rig.controller.onForeground()
        let reason = await rig.noRebateReasonAfterBuying()
        XCTAssertEqual(reason, "auth_failed", "P3 现状不变")
    }

    // MARK: - 30104 恢复后再取消（① 的缺口）

    /// 恢复后的第二次拉起被用户取消：state 用恢复后那次的、bindings 不因取消再发、二选一按用户放弃、无返利不带 auth_failed。
    func testCancelAfterRecoveryIsDeclinedWithRefreshedState() async throws {
        let rig = LaunchPermitPurchaseRig()
        await rig.tapUntilBindInFlight()
        rig.reply(TradeOperations.bindUnion, 0, LaunchPermitFixtures.recoverable())
        await eventually { rig.api.calls(TradeOperations.getUnionAuthUrl).count == 1 }
        rig.reply(
            TradeOperations.getUnionAuthUrl, 0, TradeFixtures.ok(LaunchPermitFixtures.authData("st2"))
        )
        await eventually { rig.web.hanging == 1 }
        XCTAssertEqual(rig.web.states, ["st1", "st2"], "第二次拉起用恢复后那次的 state")
        rig.web.finish(1, .cancelled)
        await eventually { rig.controller.state.dialog == LaunchPermitPurchaseRig.declined }
        await launchPermitDrain()
        XCTAssertEqual(rig.binds.count, 1, "bindings 不因取消再发")
        XCTAssertEqual(TradeFixtures.body(try XCTUnwrap(rig.binds.first))["state"] as? String, "st1")
        XCTAssertNil(rig.pending.peek(), "用户放弃：删待办")
        let reason = await rig.noRebateReasonAfterBuying()
        XCTAssertEqual(reason, "auth_declined", "不带 auth_failed")
    }
}

import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// FU-IOS-TB-AUTH-LAUNCH-PERMIT P1（D10-3930 / D10-3931 ②，共性第 25、31 条）：授权管理页淘宝首次拉起前核「前台 + 拉起许可」，
/// 只由 TaobaoAuthFlow 的 `launchAllowed`（必传，D10-4000）这一道把住。
/// 首次被拦：拉起 0 次、清 busy、不提示、不自动补拉，用户再点照常；恢复后再拉起被拦维持 `.failed`（P3 现状，D10-3716）。
/// 另钉 30104 恢复后再取消（check.md ① 的缺口）。
@MainActor
final class AuthLaunchPermitManageTests: XCTestCase {
    /// 首次拉起被拦之后页面的样子。
    private func assertBlockedQuietly(_ rig: LaunchPermitManageRig, _ why: String) {
        XCTAssertEqual(rig.web.states, [], "\(why)：拉起 0 次")
        XCTAssertNil(rig.controller.state.busyPlatform, "\(why)：busy 清掉，按钮回到可点")
        XCTAssertNil(rig.controller.state.toast, "\(why)：不提示")
        XCTAssertEqual(rig.binds.count, 0, "\(why)：bindings 0 次")
        XCTAssertEqual(rig.authUrls, 1, "\(why)：不自动重取 auth-url")
        XCTAssertEqual(rig.controller.state.phase, .content, "\(why)：列表仍在")
        XCTAssertEqual(rig.controller.state.rows.first?.canAuthorize, true, "\(why)：【去授权】仍给")
    }

    // MARK: - 首次拉起

    /// auth-url 在途 → 进后台 → 回成功（此刻仍在后台）。
    func testAuthUrlArrivingInBackgroundDoesNotLaunch() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilAuthUrlInFlight()
        rig.controller.onBackground()
        rig.replyAuthUrl(0, state: "st1")
        await launchPermitDrain()
        assertBlockedQuietly(rig, "后台里回成功")
        rig.web.release()
    }

    /// auth-url 在途 → 进后台 → 回前台（锁屏再回来，许可不恢复）→ 回成功。
    func testAuthUrlArrivingAfterReturningDoesNotLaunch() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilAuthUrlInFlight()
        rig.controller.onBackground()
        rig.controller.onForeground()
        rig.replyAuthUrl(0, state: "st1")
        await launchPermitDrain()
        assertBlockedQuietly(rig, "回前台后回成功")
        rig.web.release()
    }

    /// 后台里被拦之后回到前台：不自动补拉。
    func testBlockedLaunchIsNotResumedOnForeground() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilAuthUrlInFlight()
        rig.controller.onBackground()
        rig.replyAuthUrl(0, state: "st1")
        await launchPermitDrain()
        rig.controller.onForeground()
        await launchPermitDrain()
        assertBlockedQuietly(rig, "回前台不补拉")
        rig.web.release()
    }

    /// 对照：前台且许可在 → 照常拉起 1 次，凭证照常提交。flow 里那一道删掉、或接线误写成恒真时上面几条必须红、这条不变。
    func testForegroundWithPermitLaunchesOnce() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilSessionHanging()
        XCTAssertEqual(rig.web.states, ["st1"])
        XCTAssertEqual(rig.controller.state.busyPlatform, "taobao")
        rig.web.finish(0, LaunchPermitFixtures.credential)
        await eventually { rig.binds.count == 1 }
        rig.replyBind(0, LaunchPermitFixtures.bound())
        await eventually { rig.controller.state.busyPlatform == nil }
        XCTAssertNil(rig.controller.state.toast)
        XCTAssertEqual(rig.web.states, ["st1"], "只拉起一次")
    }

    /// 对照：点之前进过后台又回来（许可由这一次点击重新发出）→ 照常拉起。
    func testTapAfterEarlierBackgroundStillLaunches() async {
        let rig = LaunchPermitManageRig()
        rig.controller.onBackground()
        rig.controller.onForeground()
        await rig.tapUntilSessionHanging()
        XCTAssertEqual(rig.web.states, ["st1"])
        rig.web.release()
    }

    /// 被拦之后回前台用户再点：重新取 auth-url，用新 state 照常拉起 1 次。
    func testTapAgainAfterBlockedLaunches() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilAuthUrlInFlight()
        rig.controller.onBackground()
        rig.replyAuthUrl(0, state: "st1")
        await launchPermitDrain()
        rig.controller.onForeground()
        rig.controller.authorize("taobao")
        await launchPermitDrain()
        XCTAssertEqual(rig.authUrls, 2, "被拦后 busy 已清：再点重新取 auth-url")
        guard rig.authUrls == 2 else {
            rig.web.release()
            return
        }
        rig.replyAuthUrl(1, state: "st2")
        await launchPermitDrain()
        XCTAssertEqual(rig.web.states, ["st2"], "只按再点这一次拉起")
        rig.web.release()
    }

    // MARK: - 接线：传给 flow 的是「前台 + 许可」两半（D10-4000）

    /// 两半各自单独失效都要拦下。`onBackground` 同时撤两半：之后 `onForeground` 只补回前台（缺许可）；
    /// 在后台里点【去授权】只补回许可（缺前台）。
    func testLaunchPredicateNeedsBothForegroundAndPermit() async {
        let noPermit = LaunchPermitManageRig()
        await noPermit.tapUntilAuthUrlInFlight()
        noPermit.controller.onBackground()
        noPermit.controller.onForeground()
        noPermit.replyAuthUrl(0, state: "st1")
        await launchPermitDrain()
        assertBlockedQuietly(noPermit, "在前台、只缺许可")
        noPermit.web.release()

        let notForeground = LaunchPermitManageRig()
        notForeground.controller.onBackground()
        await notForeground.tapUntilAuthUrlInFlight()
        XCTAssertEqual(notForeground.controller.state.busyPlatform, "taobao", "前提：这一下点击已受理（许可已发）")
        notForeground.replyAuthUrl(0, state: "st1")
        await launchPermitDrain()
        assertBlockedQuietly(notForeground, "有许可、只缺前台")
        notForeground.web.release()

        let both = LaunchPermitManageRig()
        await both.tapUntilSessionHanging()
        XCTAssertEqual(both.web.states, ["st1"], "对照：两半都在")
        both.web.release()
    }

    // MARK: - 会话任务排入之后、真正拉起之前的窗口（D10-4007 F1）

    /// 在窗口里执行 `action`：第一次选方式时排入一个主线程任务，它排在会话任务之前、flow 选完方式之后执行。
    private func runInLaunchWindow(
        _ rig: LaunchPermitManageRig, _ action: @escaping @MainActor (AuthManageController) -> Void
    ) async {
        await rig.tapUntilAuthUrlInFlight()
        let ran = Locked(false)
        rig.web.onFirstAvailable = {
            Task { @MainActor in
                XCTAssertGreaterThanOrEqual(rig.web.availableReads, 2, "前提：flow 已选完方式、会话任务已排入")
                XCTAssertEqual(rig.web.states, [], "前提：还没拉起")
                action(rig.controller)
                ran.set(true)
            }
        }
        rig.replyAuthUrl(0, state: "st1")
        await eventually("前提：窗口里的动作已执行") { ran.get() }
        await launchPermitDrain()
    }

    /// 只有会话任务里、贴着拉起的那一处核对拦得住：删掉它（或挪到排任务之前）必须红。
    func testBackgroundInsideLaunchWindowDoesNotLaunch() async {
        for returning in [false, true] {
            let rig = LaunchPermitManageRig()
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
        let rig = LaunchPermitManageRig()
        await runInLaunchWindow(rig) { $0.leave() }
        XCTAssertEqual(rig.web.states, [], "窗口里离页：拉起 0 次")
        XCTAssertEqual(rig.binds.count, 0)
        XCTAssertNil(rig.controller.state.toast)
        rig.web.release()
    }

    // MARK: - 恢复后再拉起（P3 现状）

    /// bindings 在途时进后台 → 30104 → 重新取 auth-url → 许可已撤，不再拉起，维持「授权未完成」提示。
    func testBlockedRelaunchAfterRecoveryKeepsFailedToast() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilBindInFlight()
        rig.controller.onBackground()
        rig.replyBind(0, LaunchPermitFixtures.recoverable())
        await eventually { rig.authUrls == 2 }
        rig.replyAuthUrl(1, state: "st2")
        await eventually { rig.controller.state.toast != nil }
        XCTAssertEqual(rig.controller.state.toast?.key, AuthManageController.authFailedKey)
        XCTAssertNil(rig.controller.state.busyPlatform)
        XCTAssertEqual(rig.web.states, ["st1"], "不自动再拉起")
        XCTAssertEqual(rig.binds.count, 1)
    }

    // MARK: - 30104 恢复后再取消（① 的缺口）

    /// 恢复后的第二次拉起被用户取消：state 用恢复后那次的、bindings 不因取消再发、不提示，再点照常重新取 auth-url。
    func testCancelAfterRecoveryUsesRefreshedStateAndSendsNoMoreBindings() async throws {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilBindInFlight()
        rig.replyBind(0, LaunchPermitFixtures.recoverable())
        await eventually { rig.authUrls == 2 }
        rig.replyAuthUrl(1, state: "st2")
        await eventually { rig.web.hanging == 1 }
        XCTAssertEqual(rig.web.states, ["st1", "st2"], "第二次拉起用恢复后那次的 state")
        rig.web.finish(1, .cancelled)
        await eventually { rig.controller.state.busyPlatform == nil }
        await launchPermitDrain()
        XCTAssertEqual(rig.binds.count, 1, "bindings 不因取消再发")
        XCTAssertEqual(TradeFixtures.body(try XCTUnwrap(rig.binds.first))["state"] as? String, "st1")
        XCTAssertNil(rig.controller.state.toast)
        XCTAssertEqual(rig.authUrls, 2)
        rig.controller.authorize("taobao")
        await eventually { rig.authUrls == 3 }
        rig.replyAuthUrl(2, state: "st3")
        await eventually { rig.web.hanging == 1 }
        XCTAssertEqual(rig.web.states.last, "st3", "再点用新的一次 state，不沿用旧的")
        rig.web.release()
    }
}

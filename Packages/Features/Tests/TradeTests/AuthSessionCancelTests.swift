import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// FU-IOS-TB-AUTH-LAUNCH-PERMIT P2（D10-3930 / D10-3931 ③）：会话重置 / 离页时收掉本次授权会话，只收自己那一次。
/// - 授权会话挂起时离页、作废 → 本次会话 cancel 恰 1 次，晚到结果忽略，bindings 0 次；
/// - 不挂在 onBackground 上；不收别页的会话；在途 bindings / auth-url 不因本单多取消（仍按 alive / calls.cancel 处理）。
/// 登出、换号、撤回同意、换环境的真实入口在 AppTests/AuthSessionResetRouteTests；系统会话的 cancel 次数在
/// AppTests/AuthSessionCancelWiringTests。
@MainActor
final class AuthSessionCancelTests: XCTestCase {
    /// 会话已被收掉：恰一次、晚到的凭证不再交付、bindings 0 次。
    private func assertCancelledOnce(
        _ web: LaunchPermitWebCode, index: Int = 0, binds: @MainActor () -> Int, _ why: String
    ) async {
        XCTAssertEqual(web.cancelled, [index], "\(why)：本次会话 cancel 恰 1 次")
        XCTAssertFalse(web.finish(index, LaunchPermitFixtures.credential), "\(why)：晚到的结果忽略")
        await launchPermitDrain()
        XCTAssertEqual(binds(), 0, "\(why)：bindings 0 次")
        web.release()
    }

    // MARK: - 授权管理页

    func testManageLeaveCancelsHangingSession() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilSessionHanging()
        rig.controller.leave()
        await launchPermitDrain()
        XCTAssertNil(rig.controller.state.toast, "离页不提示")
        await assertCancelledOnce(rig.web, binds: { rig.binds.count }, "离页")
    }

    func testManageRevokeBySessionChangeCancelsHangingSession() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilSessionHanging()
        rig.owned.set(false)
        rig.controller.sessionChanged()
        await launchPermitDrain()
        XCTAssertTrue(rig.controller.revoked, "前提：本页已作废")
        XCTAssertNil(rig.controller.state.toast, "作废不提示授权失败")
        await assertCancelledOnce(rig.web, binds: { rig.binds.count }, "会话变化作废")
    }

    /// 没收到会话变化通知、回前台自查发现归属变了。
    func testManageRevokeOnForegroundCancelsHangingSession() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilSessionHanging()
        rig.owned.set(false)
        rig.controller.onBackground()
        rig.controller.onForeground()
        await launchPermitDrain()
        XCTAssertTrue(rig.controller.revoked, "前提：本页已作废")
        await assertCancelledOnce(rig.web, binds: { rig.binds.count }, "回前台自查作废")
    }

    /// 先作废再离页：仍然只收一次。
    func testManageRevokeThenLeaveCancelsOnlyOnce() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilSessionHanging()
        rig.owned.set(false)
        rig.controller.sessionChanged()
        rig.controller.leave()
        await launchPermitDrain()
        rig.controller.leave()
        await launchPermitDrain()
        await assertCancelledOnce(rig.web, binds: { rig.binds.count }, "作废再离页")
    }

    /// 30104 恢复后挂着的是第二次会话：离页收的是这一次。
    func testManageLeaveCancelsRecoveredSession() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilBindInFlight()
        rig.replyBind(0, LaunchPermitFixtures.recoverable())
        await eventually { rig.authUrls == 2 }
        rig.replyAuthUrl(1, state: "st2")
        await eventually { rig.web.hanging == 1 }
        rig.controller.leave()
        await launchPermitDrain()
        await assertCancelledOnce(rig.web, index: 1, binds: { rig.binds.count - 1 }, "恢复后离页")
    }

    /// 会话变化但归属没变（刷新等）：不收会话，凭证照常提交。
    func testManageSessionChangeWithSameOwnerKeepsSession() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilSessionHanging()
        rig.controller.sessionChanged()
        await launchPermitDrain()
        XCTAssertEqual(rig.web.cancelled, [], "归属没变不收")
        XCTAssertTrue(rig.web.finish(0, LaunchPermitFixtures.credential))
        await eventually { rig.binds.count == 1 }
    }

    /// 进后台 / 被盖住、再回来：不收会话（系统授权页自己就可能使场景 inactive），凭证照常提交。
    func testManageBackgroundKeepsSession() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilSessionHanging()
        rig.controller.onBackground()
        await launchPermitDrain()
        XCTAssertEqual(rig.web.cancelled, [], "onBackground 不收会话")
        rig.controller.onForeground()
        await launchPermitDrain()
        XCTAssertEqual(rig.web.cancelled, [])
        XCTAssertTrue(rig.web.finish(0, LaunchPermitFixtures.credential))
        await eventually { rig.binds.count == 1 }
    }

    // MARK: - 在途 bindings / auth-url 不因本单多取消（钉现状）

    /// 授权步骤已结束、bindings 在途时离页：没有会话可收；请求只按既有的 calls.cancel 作废，不补发、不提示。
    func testManageLeaveDuringBindingsCancelsNoSession() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilBindInFlight()
        rig.controller.leave()
        await launchPermitDrain()
        XCTAssertEqual(rig.web.cancelled, [], "会话步骤已结束，没有会话可收")
        XCTAssertEqual(rig.binds.count, 1, "bindings 不补发")
        XCTAssertEqual(rig.api.pendingCount(), 0, "在途 bindings 由既有 calls.cancel 取消")
        XCTAssertEqual(rig.authUrls, 1)
        XCTAssertNil(rig.controller.state.toast)
    }

    /// 只进后台时在途 bindings 不取消、照常结算。
    func testManageBackgroundDuringBindingsStillSettles() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilBindInFlight()
        rig.controller.onBackground()
        await launchPermitDrain()
        XCTAssertEqual(rig.api.pendingCount(), 1, "bindings 仍在途")
        rig.replyBind(0, LaunchPermitFixtures.bound())
        await eventually { rig.controller.state.busyPlatform == nil }
        XCTAssertNil(rig.controller.state.toast)
        XCTAssertEqual(rig.binds.count, 1)
    }

    /// auth-url 在途时离页：还没有会话，不拉起、不收。
    func testManageLeaveDuringAuthUrlLaunchesNothing() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilAuthUrlInFlight()
        rig.controller.leave()
        rig.replyAuthUrl(0, state: "st1")
        await launchPermitDrain()
        XCTAssertEqual(rig.web.states, [])
        XCTAssertEqual(rig.web.cancelled, [])
        XCTAssertEqual(rig.binds.count, 0)
    }

    /// 授权已正常结束再离页：没有会话可收。
    func testManageLeaveAfterFinishedSessionCancelsNothing() async {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilSessionHanging()
        rig.web.finish(0, .cancelled)
        await eventually { rig.controller.state.busyPlatform == nil }
        rig.controller.leave()
        await launchPermitDrain()
        XCTAssertEqual(rig.web.cancelled, [])
        XCTAssertEqual(rig.binds.count, 0)
    }

    // MARK: - 购买页

    func testPurchaseLeaveCancelsHangingSession() async {
        let rig = LaunchPermitPurchaseRig()
        await rig.tapUntilSessionHanging()
        rig.controller.leave()
        await launchPermitDrain()
        XCTAssertNotEqual(rig.controller.state.dialog, LaunchPermitPurchaseRig.declined, "离页不给二选一")
        XCTAssertNotEqual(rig.controller.state.dialog, LaunchPermitPurchaseRig.failed)
        XCTAssertNil(rig.pending.peek(), "离页删本页待办（既有）")
        XCTAssertEqual(rig.opens.count, 1)
        await assertCancelledOnce(rig.web, binds: { rig.binds.count }, "购买页离页")
    }

    func testPurchaseBackgroundKeepsSession() async {
        let rig = LaunchPermitPurchaseRig()
        await rig.tapUntilSessionHanging()
        rig.controller.onBackground()
        await launchPermitDrain()
        XCTAssertEqual(rig.web.cancelled, [], "onBackground 不收会话")
        rig.controller.onForeground()
        await launchPermitDrain()
        XCTAssertEqual(rig.web.cancelled, [])
        XCTAssertTrue(rig.web.finish(0, LaunchPermitFixtures.credential))
        await eventually { rig.binds.count == 1 }
    }

    func testPurchaseLeaveDuringBindingsCancelsNoSession() async {
        let rig = LaunchPermitPurchaseRig()
        await rig.tapUntilBindInFlight()
        rig.controller.leave()
        await launchPermitDrain()
        XCTAssertEqual(rig.web.cancelled, [], "会话步骤已结束，没有会话可收")
        XCTAssertEqual(rig.binds.count, 1, "bindings 不补发")
        XCTAssertEqual(rig.api.pendingCount(), 0, "在途 bindings 由既有 calls.cancel 取消")
        XCTAssertEqual(rig.opens.count, 1, "不自动 open")
    }

    func testPurchaseBackgroundDuringBindingsStillSettles() async {
        let rig = LaunchPermitPurchaseRig()
        await rig.tapUntilBindInFlight()
        rig.controller.onBackground()
        await launchPermitDrain()
        XCTAssertEqual(rig.api.pendingCount(), 1, "bindings 仍在途")
        rig.reply(TradeOperations.bindUnion, 0, LaunchPermitFixtures.bound())
        await eventually { rig.controller.state.dialog == nil }
        XCTAssertEqual(rig.opens.count, 1, "后台不自动 open")
        rig.controller.onForeground()
        await eventually { rig.opens.count == 2 }
    }

    // MARK: - 不误收别页的会话

    /// 两页共用一个授权器：B 页会话挂着，没在授权的 A 页（授权管理、购买）离开 → B 的会话不动，照常完成。
    func testIdlePageLeavingKeepsOtherPagesSession() async {
        let web = LaunchPermitWebCode()
        let active = LaunchPermitManageRig(web: web)
        let idleManage = LaunchPermitManageRig(web: web)
        let idlePurchase = LaunchPermitPurchaseRig(web: web)
        await idlePurchase.openAuthSheet()
        await active.tapUntilSessionHanging()
        idleManage.owned.set(false)
        idleManage.controller.sessionChanged()
        idleManage.controller.leave()
        idlePurchase.controller.leave()
        await launchPermitDrain()
        XCTAssertEqual(web.cancelled, [], "别页离开不收 B 的会话")
        XCTAssertTrue(web.finish(0, LaunchPermitFixtures.credential))
        await eventually { active.binds.count == 1 }
        XCTAssertEqual(idleManage.binds.count + idlePurchase.binds.count, 0)
    }

    /// 两页的会话都挂着（假授权器不互相取代）：A 离开只收 A 那一次，B 的照常完成。
    func testLeavingPageCancelsOnlyItsOwnSession() async {
        let web = LaunchPermitWebCode()
        let pageA = LaunchPermitManageRig(web: web)
        let pageB = LaunchPermitPurchaseRig(web: web)
        await pageA.tapUntilSessionHanging()
        await pageB.openAuthSheet()
        pageB.controller.authorize()
        await eventually { web.hanging == 2 }
        pageA.controller.leave()
        await launchPermitDrain()
        XCTAssertFalse(web.cancelled.contains(1), "B 的会话不动")
        XCTAssertTrue(web.finish(1, LaunchPermitFixtures.credential))
        await eventually { pageB.binds.count == 1 }
        XCTAssertEqual(web.cancelled, [0], "只收 A 自己那一次")
        XCTAssertEqual(pageA.binds.count, 0)
        web.release()
    }
}

import CouliNetwork
import Foundation
@testable import Trade
import TradeJump
import XCTest

/// FU-IOS-TB-AUTH-LAUNCH-PERMIT P2（D10-3930 / D10-3931 ③）：会话重置 / 离页时收掉本次授权会话，只收自己那一次。
/// - 授权会话挂起时离页、作废 → 本次会话 cancel 恰 1 次，晚到结果忽略，bindings 0 次；
/// - 不挂在 onBackground 上；不收别页的会话；在途 auth-url 随离页取消；
///   授权管理页已提交的 bindings 离页后继续结算（BR-ID-17，同账号重进仍是确认中），换号作废仍取消；购买页照旧取消。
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

    // MARK: - 在途 bindings / auth-url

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

// MARK: - 授权管理页：已提交的 bindings 离页后继续确认（BR-ID-17）

extension AuthSessionCancelTests {
    private static let ownerA = RequestOwnership(account: "user-a", generation: 1, epoch: 0)
    private static let ownerB = RequestOwnership(account: "user-b", generation: 2, epoch: 0)

    /// 授权步骤已结束、bindings 在途时离页：没有会话可收，已提交的那一次不取消、不作废、不补发；
    /// 不论结果如何，离开的页面不恢复授权、不重读、不提示。
    func testManageLeaveDuringBindingsCancelsNoSession() async throws {
        for result in [LaunchPermitFixtures.bound(), LaunchPermitFixtures.recoverable()] {
            let rig = LaunchPermitManageRig()
            await rig.tapUntilBindInFlight()
            let index = try XCTUnwrap(rig.api.index(of: TradeOperations.bindUnion))
            rig.controller.leave()
            await launchPermitDrain()
            XCTAssertEqual(rig.web.cancelled, [], "会话步骤已结束，没有会话可收")
            XCTAssertEqual(rig.api.pendingCount(), 1, "已提交的 bindings 继续等结果")
            XCTAssertTrue(rig.api.isValid(index), "已提交的 bindings 不被作废")
            let sent = rig.api.calls.count
            rig.replyBind(0, result)
            await launchPermitDrain()
            XCTAssertEqual(rig.api.pendingCount(), 0)
            XCTAssertEqual(rig.api.calls.count, sent, "离开的页面不再发任何请求")
            XCTAssertEqual(rig.binds.count, 1, "bindings 不补发")
            XCTAssertEqual(rig.authUrls, 1)
            XCTAssertEqual(rig.web.states, ["st1"], "不再拉起")
            XCTAssertNil(rig.controller.state.toast)
        }
    }

    /// 换号作废不是正常离页：在途 bindings 照旧取消并作废。
    func testManageRevokeDuringBindingsStillCancelsRequest() async throws {
        let rig = LaunchPermitManageRig()
        await rig.tapUntilBindInFlight()
        let index = try XCTUnwrap(rig.api.index(of: TradeOperations.bindUnion))
        rig.owned.set(false)
        rig.controller.sessionChanged()
        await launchPermitDrain()
        XCTAssertTrue(rig.controller.revoked, "前提：本页已作废")
        XCTAssertEqual(rig.api.pendingCount(), 0, "作废取消在途 bindings")
        XCTAssertFalse(rig.api.isValid(index))
        XCTAssertEqual(rig.web.cancelled, [])
        XCTAssertEqual(rig.binds.count, 1)
        XCTAssertEqual(rig.authUrls, 1)
        XCTAssertNil(rig.controller.state.toast)
    }

    /// 离页重进：同账号接着确认且点不出第二次，另一账号看不到这笔；结果只让同账号当前页重读一次。
    func testManageReopenedDuringBindingsKeepsConfirmingForSameOwnerOnly() async throws {
        let api = FakeTradeApi()
        let web = LaunchPermitWebCode()
        let shared = AuthManageConfirmations()
        let status = Locked("unbound")
        api.auto = { call in
            call.operationId == TradeOperations.listUnionBindings
                ? TradeFixtures.ok(["items": [["platform": "taobao", "status": status.get()]]]) : nil
        }
        let origin = managePage(api, web, shared, Self.ownerA)
        await load(origin)
        web.scripted = [LaunchPermitFixtures.credential]
        origin.authorize("taobao")
        await eventually("前提：auth-url 已发出") { api.calls(TradeOperations.getUnionAuthUrl).count == 1 }
        let url = try XCTUnwrap(api.index(of: TradeOperations.getUnionAuthUrl))
        api.reply(url, TradeFixtures.ok(LaunchPermitFixtures.authData("st1")))
        await eventually("前提：bindings 已发出") { api.calls(TradeOperations.bindUnion).count == 1 }
        origin.leave()

        let reopened = managePage(api, web, shared, Self.ownerA)
        let other = managePage(api, web, shared, Self.ownerB)
        await load(reopened)
        await load(other)
        XCTAssertEqual(reopened.state.confirmingPlatform, "taobao", "同账号重进仍是确认中")
        XCTAssertNil(other.state.busyPlatform, "另一账号不显示别人的确认")
        reopened.authorize("taobao")
        await launchPermitDrain()
        XCTAssertEqual(api.calls(TradeOperations.getUnionAuthUrl).count, 1, "确认中点不出第二次授权")
        XCTAssertEqual(api.calls(TradeOperations.bindUnion).count, 1, "不重复提交")

        let reads = api.calls(TradeOperations.listUnionBindings).count
        status.set("active")
        let bind = try XCTUnwrap(api.index(of: TradeOperations.bindUnion))
        api.reply(bind, LaunchPermitFixtures.bound())
        await eventually("以重读的列表为准") { reopened.state.rows.first?.authorized == true }
        await launchPermitDrain()
        XCTAssertNil(reopened.state.busyPlatform)
        XCTAssertEqual(api.calls(TradeOperations.listUnionBindings).count, reads + 1, "只有当前页重读一次")
        XCTAssertEqual(other.state.rows.first?.authorized, false, "另一账号不受影响")
        XCTAssertEqual(api.expected(TradeOperations.bindUnion), [Self.ownerA], "只按提交时的账号发出一次")
        XCTAssertEqual(web.states, ["st1"])
        for page in [origin, reopened, other] {
            XCTAssertNil(page.state.toast)
        }
    }

    private func managePage(
        _ api: FakeTradeApi, _ web: LaunchPermitWebCode, _ shared: AuthManageConfirmations, _ owner: RequestOwnership
    ) -> AuthManageController {
        let ports = FakePorts()
        return AuthManageController(
            api: api, executor: TradeJumpExecutor(ports: ports, baichuan: UnavailableBaichuan(), sink: FakeSink()),
            ports: ports, webCode: web, baichuan: UnavailableBaichuan(), ownership: owner, confirmations: shared
        )
    }

    private func load(_ page: AuthManageController) async {
        page.load()
        await eventually("前提：列表已加载") { page.state.phase == .content }
    }
}

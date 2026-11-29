@testable import Couli
import Foundation
import Login
import Router
import Trade
import XCTest

/// FU-IOS-TB-AUTH-LAUNCH-PERMIT P2（D10-3931 ③）：登出、换号、撤回隐私同意、换环境四条重置只从既有入口驱动，页面与授权器都是 AppTrade
/// 的真实接线（真实 `SystemWebAuthSessionLauncher`，系统会话的 start / cancel 被截获，不弹系统页）。
///
/// d492f6a 上的链（读码）：
/// - 登出 / 换号：`RouterLoginHost.sessionSynced` → `AppRouting.sessionStateChanged` → `AppLogin.sessionVersion` → 只通知授权管理页
///   `sessionChanged()`（作废）；购买页不通知；
/// - 撤回同意：`PrivacyController.withdraw` → `AppRouting.privacyAction(.withdraw)` → `Router.enteredBasicMode()` 清栈 →
///   `AppTrade.pageLeft` → 两页 `leave()`；不动 `sessionVersion`；
/// - 换环境：`EnvironmentStore.switchTo` 只作废网络、跑清理器；既不动 `sessionVersion`，也不清导航栈——两页都收不到任何通知。
@MainActor
final class AuthSessionResetRouteTests: AuthSessionRouteTestCase {
    // MARK: - 登出

    func testLogoutCancelsManageSession() async throws {
        let scene = try await manageScene()
        await logOut(scene)
        await assertReset(scene, "登出 · 授权管理页")
        XCTAssertEqual(scene.manage?.revoked, true)
    }

    func testLogoutCancelsPurchaseSession() async throws {
        let scene = try await purchaseScene()
        await logOut(scene)
        await assertReset(scene, "登出 · 购买页")
    }

    // MARK: - 换号

    /// 清 A 的会话、保存 B 的会话，再走登录完成后的会话同步出口（LoginHost.sessionSynced）。
    private func switchAccount(_ scene: Scene) throws {
        let fixture = scene.rig.fixture
        fixture.network.client.signOut()
        try fixture.tokens.save(access: "at-b", refresh: "rt-b", scope: "full", account: "user-b")
        XCTAssertEqual(scene.rig.trade.requestOwnership().account, "user-b", "前提：当前是 B")
        fixture.login.host.sessionSynced()
        XCTAssertTrue(inStack(scene), "前提：页面仍在栈里")
    }

    func testAccountSwitchCancelsManageSession() async throws {
        let scene = try await manageScene()
        try switchAccount(scene)
        await assertReset(scene, "换号 · 授权管理页")
        XCTAssertEqual(scene.manage?.revoked, true)
    }

    func testAccountSwitchCancelsPurchaseSession() async throws {
        let scene = try await purchaseScene()
        try switchAccount(scene)
        await assertReset(scene, "换号 · 购买页")
    }

    // MARK: - 撤回隐私同意

    private func withdraw(_ scene: Scene) {
        scene.rig.fixture.privacy.withdraw()
        XCTAssertTrue(scene.rig.trade.basicMode, "前提：已进基本模式")
        XCTAssertFalse(inStack(scene), "前提：撤回清了导航栈（经离页这条链）")
    }

    func testConsentWithdrawalCancelsManageSession() async throws {
        let scene = try await manageScene()
        withdraw(scene)
        await assertReset(scene, "撤回同意 · 授权管理页")
    }

    func testConsentWithdrawalCancelsPurchaseSession() async throws {
        let scene = try await purchaseScene()
        withdraw(scene)
        await assertReset(scene, "撤回同意 · 购买页")
    }

    // MARK: - 换环境

    func testEnvironmentSwitchCancelsManageSession() async throws {
        let scene = try await manageScene()
        try switchEnvironment(scene)
        await assertReset(scene, "换环境 · 授权管理页")
    }

    func testEnvironmentSwitchCancelsPurchaseSession() async throws {
        let scene = try await purchaseScene()
        try switchEnvironment(scene)
        await assertReset(scene, "换环境 · 购买页")
    }

    // MARK: - 离页

    func testPoppingThePageCancelsManageSession() async throws {
        let scene = try await manageScene()
        scene.rig.router.close(scene.destination)
        await assertReset(scene, "离页 · 授权管理页")
    }

    func testPoppingThePageCancelsPurchaseSession() async throws {
        let scene = try await purchaseScene()
        scene.rig.router.close(scene.destination)
        await assertReset(scene, "离页 · 购买页")
    }

    // MARK: - 对照：不该收的

    /// 场景 inactive / 后台再回来、被别的页面盖住：不收（系统授权页自己就可能使场景 inactive）。
    func testSceneAndCoverNeverCancelManageSession() async throws {
        let scene = try await manageScene()
        scene.rig.trade.sceneChanged(active: false)
        await assertKept("场景 inactive")
        scene.rig.trade.sceneChanged(active: true)
        await assertKept("场景回来")
        _ = try scene.rig.openProductRoute()
        await assertKept("被别的页面盖住")
        XCTAssertTrue(inStack(scene))
    }

    func testSceneAndCoverNeverCancelPurchaseSession() async throws {
        let scene = try await purchaseScene()
        scene.rig.trade.sceneChanged(active: false)
        await assertKept("场景 inactive")
        scene.rig.trade.sceneChanged(active: true)
        await assertKept("场景回来")
        _ = try scene.rig.openManageRoute()
        await assertKept("被别的页面盖住")
        XCTAssertTrue(inStack(scene))
    }

    /// 会话版本变化但身份没变（刷新、登录状态同步）：不收。
    func testSessionSyncWithSameIdentityKeepsManageSession() async throws {
        let scene = try await manageScene()
        let before = scene.rig.fixture.login.sessionVersion
        scene.rig.fixture.login.host.sessionSynced()
        XCTAssertGreaterThan(scene.rig.fixture.login.sessionVersion, before, "前提：会话版本变化")
        await assertKept("身份没变 · 授权管理页")
        XCTAssertEqual(scene.manage?.revoked, false)
    }

    func testSessionSyncWithSameIdentityKeepsPurchaseSession() async throws {
        let scene = try await purchaseScene()
        scene.rig.fixture.login.host.sessionSynced()
        await assertKept("身份没变 · 购买页")
    }

    /// 栈里另一页（没在授权）出栈：不收本页的会话。
    func testPoppingAnotherPageKeepsTheSession() async throws {
        let rig = makeRig()
        let product = try rig.openProductRoute()
        let idle = rig.purchasePage(product)
        let destination = try rig.openManageRoute()
        let manage = rig.managePage(destination)
        await rig.tap(manage)
        try await assertStarted()
        rig.router.path.removeAll { $0.id == product.id }
        XCTAssertTrue(idle.isLeft, "前提：另一页已离开")
        await assertKept("别页离开")
    }
}

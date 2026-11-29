import Config
@testable import Couli
import CouliNetwork
import Foundation
import Login
import Trade
import XCTest

/// 授权会话重置的补充（D10-4007）：购买页用生产来源（AppOrders.pendingSlot）、换环境失败那一路、令牌存储瞬时读失败不误收。
@MainActor
final class AuthSessionResetProductionTests: AuthSessionRouteTestCase {
    // MARK: - 生产来源（F5）

    func testLogoutCancelsPurchaseSessionWithPendingSlotSource() async throws {
        let scene = try await purchaseScene(pendingSlot: true)
        await logOut(scene)
        await assertReset(scene, "登出 · 购买页（AppOrders 来源）")
        XCTAssertNil(scene.purchase?.state.dialog, "弹层收起")
    }

    func testEnvironmentSwitchCancelsPurchaseSessionWithPendingSlotSource() async throws {
        let scene = try await purchaseScene(pendingSlot: true)
        try switchEnvironment(scene)
        await assertReset(scene, "换环境 · 购买页（AppOrders 来源）")
    }

    func testSessionSyncWithSameIdentityKeepsPurchaseSessionWithPendingSlotSource() async throws {
        let scene = try await purchaseScene(pendingSlot: true)
        scene.rig.fixture.login.host.sessionSynced()
        await assertKept("身份没变 · 购买页（AppOrders 来源）")
    }

    // MARK: - 换环境失败（F6）

    /// 清理器（删令牌）失败：留在旧环境，但网络已作废，归属已不是当前的 → 同样收会话。
    private func failToSwitchEnvironment(_ scene: Scene) {
        let fixture = scene.rig.fixture
        let before = fixture.network.client.invalidationTicket
        fixture.tokens.failClears = true
        XCTAssertThrowsError(try fixture.routing.environment.switchTo(.staging), "前提：切换失败")
        fixture.tokens.failClears = false
        XCTAssertEqual(fixture.routing.environment.current.id, "test", "前提：留在旧环境")
        XCTAssertGreaterThan(fixture.network.client.invalidationTicket, before, "前提：作废世代已推进")
        XCTAssertTrue(inStack(scene), "前提：页面仍在栈里")
    }

    func testFailedEnvironmentSwitchCancelsManageSession() async throws {
        let scene = try await manageScene()
        failToSwitchEnvironment(scene)
        await assertReset(scene, "换环境失败 · 授权管理页")
    }

    func testFailedEnvironmentSwitchCancelsPurchaseSession() async throws {
        let scene = try await purchaseScene()
        failToSwitchEnvironment(scene)
        await assertReset(scene, "换环境失败 · 购买页")
    }

    // MARK: - 令牌存储瞬时读失败（F2）

    /// 会话通知到达时令牌存储恰好读不出（身份没变、世代没变）：不收会话、不动弹层与待办。
    private func syncWhileTokensUnreadable(_ scene: Scene) async {
        let fixture = scene.rig.fixture
        let version = fixture.login.sessionVersion
        fixture.store.failReads(fromNth: 1)
        fixture.login.host.sessionSynced()
        XCTAssertGreaterThan(fixture.login.sessionVersion, version, "前提：通知已发出")
        await assertKept("令牌瞬时读失败")
        fixture.store.stopFailing()
    }

    private func assertPurchaseUntouched(_ scene: Scene) {
        XCTAssertEqual(scene.purchase?.state.dialog, .authSheet(platform: "taobao", busy: true), "弹层不动")
        XCTAssertNil(scene.purchase?.state.toast, "不提示")
        XCTAssertEqual(scene.rig.trade.pending.peek()?["kind"] as? String, "auth", "待办保留")
    }

    func testUnreadableTokensKeepPurchaseSession() async throws {
        let scene = try await purchaseScene()
        assertPurchaseUntouched(scene)
        await syncWhileTokensUnreadable(scene)
        assertPurchaseUntouched(scene)
    }

    func testUnreadableTokensKeepPurchaseSessionWithPendingSlotSource() async throws {
        let scene = try await purchaseScene(pendingSlot: true)
        assertPurchaseUntouched(scene)
        await syncWhileTokensUnreadable(scene)
        assertPurchaseUntouched(scene)
    }

    func testUnreadableTokensKeepManageSession() async throws {
        let scene = try await manageScene()
        await syncWhileTokensUnreadable(scene)
        XCTAssertEqual(scene.manage?.revoked, false)
    }
}

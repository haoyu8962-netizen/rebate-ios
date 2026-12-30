import ClientCore
import Config
@testable import Couli
import CouliNetwork
import Foundation
import Login
import Router
import Trade
import XCTest

/// 授权会话重置用例的共用现场（FU-IOS-TB-AUTH-LAUNCH-PERMIT P2）：AppTrade 真实接线，系统会话被截获；一页会话挂着。
/// 现场在点【去授权】之前就登记收尾（清栈离页、清待办），前提不成立即抛错，不带着坏现场继续（D10-4007 F7）。
@MainActor
class AuthSessionRouteTestCase: XCTestCase {
    struct NotReady: Error {}

    /// 一页会话挂着的现场。
    struct Scene {
        let rig: AuthResetRig
        let destination: RouteDestination
        var manage: AuthManageController?
        var purchase: OpenPurchaseController?
    }

    private(set) var suiteName = ""
    private(set) var defaults: UserDefaults!
    private(set) var probe: AuthSystemSessionProbe!

    override func setUpWithError() throws {
        guard !ProcessInfo.processInfo.arguments.contains(DebugFakeLoginServer.launchArgument) else {
            throw XCTSkip("本进程开着假服务：装配走 DebugFakeTrade，这条不适用")
        }
        suiteName = "AuthSessionRouteTestCase.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        AppStubProtocol.reset()
        AuthResetStub.install()
        probe = try AuthSystemSessionProbe.installed(for: self)
    }

    override func tearDown() {
        // 收尾在 teardown block 里（先于 tearDown）：用例不论成败，到这里都必须已是系统实现
        XCTAssertEqual(AuthSystemSessionProbe.current(), AuthSystemSessionProbe.original, "start / cancel 已还原")
        probe = nil
        UserDefaultsWebCodeAttempts().clear()
        if !suiteName.isEmpty {
            defaults?.removePersistentDomain(forName: suiteName)
            try? ClientFile(name: suiteName + ".json").write(nil)
            try? FileManager.default
                .removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suiteName))
        }
        AppStubProtocol.reset()
    }

    /// 真实组合；还原之前清栈（两页离开、归属失效）、清待办。
    func makeRig() -> AuthResetRig {
        let rig = AuthResetRig.make(suiteName: suiteName, defaults: defaults)
        XCTAssertTrue(rig.trade.webCode is WebAuthSessionWebCodeAuthorizer, "前提：真实授权器")
        probe.beforeRestore {
            rig.fixture.store.disarm()
            rig.fixture.store.stopFailing()
            rig.router.path.removeAll()
            rig.trade.pending.clear()
        }
        return rig
    }

    func manageScene() async throws -> Scene {
        let rig = makeRig()
        let destination = try rig.openManageRoute()
        let controller = rig.managePage(destination)
        await rig.tap(controller)
        try await assertStarted()
        return Scene(rig: rig, destination: destination, manage: controller)
    }

    /// `pendingSlot`：像生产（AppSearch）一样把来源换成 AppOrders 带 slot 的那一份（D10-4007 F5）。
    func purchaseScene(pendingSlot: Bool = false) async throws -> Scene {
        let rig = makeRig()
        let destination = try rig.openProductRoute()
        let controller = rig.purchasePage(destination)
        if pendingSlot {
            _ = rig.fixture.orders.pendingSlot(for: destination, purchase: controller, trade: rig.trade)
            XCTAssertEqual(controller.jumpOrigin?()?.contains("#slot"), true, "前提：来源是 AppOrders 那一份")
        }
        await rig.tap(controller)
        try await assertStarted()
        return Scene(rig: rig, destination: destination, purchase: controller)
    }

    func assertStarted() async throws {
        await authResetWait { probe.starts == 1 }
        XCTAssertEqual(probe.starts, 1, "前提：系统授权会话已启动")
        XCTAssertEqual(probe.cancels(), 0, "前提：会话挂着")
        guard probe.starts == 1 else { throw NotReady() }
    }

    func inStack(_ scene: Scene) -> Bool {
        scene.rig.router.path.contains { $0.id == scene.destination.id }
    }

    /// 本次会话恰收一次、没有新会话、bindings 0 次。
    func assertReset(_ scene: Scene, _ why: String) async {
        await authResetDrain()
        XCTAssertEqual(probe.cancels(), 1, "\(why)：会话 cancel 恰 1 次")
        XCTAssertEqual(probe.starts, 1, "\(why)：不再拉起")
        XCTAssertEqual(AuthResetStub.binds, 0, "\(why)：bindings 0 次")
        if let purchase = scene.purchase {
            XCTAssertNotEqual(
                purchase.state.dialog, .authDeclined(platform: "taobao", failed: true), "\(why)：不当成授权失败"
            )
        }
    }

    /// 会话没动。
    func assertKept(_ why: String) async {
        await authResetDrain()
        XCTAssertEqual(probe.cancels(), 0, "\(why)：会话不收")
        XCTAssertEqual(probe.starts, 1, why)
    }

    // MARK: - 既有入口

    func logOut(_ scene: Scene) async {
        let before = scene.rig.fixture.login.sessionVersion
        let ended = await scene.rig.fixture.login.logout()
        XCTAssertTrue(ended, "前提：已登出")
        XCTAssertGreaterThan(scene.rig.fixture.login.sessionVersion, before, "前提：会话版本变化")
        XCTAssertTrue(inStack(scene), "前提：页面仍在栈里（不是靠离页收的）")
    }

    func switchEnvironment(_ scene: Scene) throws {
        let client = scene.rig.fixture.network.client
        let before = client.invalidationTicket
        try scene.rig.fixture.routing.environment.switchTo(.staging)
        XCTAssertEqual(scene.rig.fixture.routing.environment.current, .staging, "前提：已切换")
        XCTAssertGreaterThan(client.invalidationTicket, before, "前提：作废世代已推进（归属已不是当前的）")
    }
}

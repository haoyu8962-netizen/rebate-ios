@testable import Couli
import Purchase
import Router
import Trade
import UIKit
import XCTest

/// bindUnion 已提交后页面暂时不可见。30153 是该平台的停用状态，回来后仍要显示。
@MainActor
final class AuthManageCoveredBlockTests: XCTestCase {
    private enum Cover {
        case help
        case background
    }

    func testBinding30153UnderHelpKeepsPlatformBlockedOnReturn() async throws {
        try await checkBlockedAfterReturn(from: .help)
    }

    func testBinding30153InBackgroundKeepsPlatformBlockedOnReturn() async throws {
        try await checkBlockedAfterReturn(from: .background)
    }

    private func checkBlockedAfterReturn(from cover: Cover) async throws {
        try A11yTree.enable(self)
        let scene = try AuthConfirmationScene()
        addTeardownBlock { @MainActor in await scene.finish() }
        let page = try await scene.open()
        let binding = try await scene.beginBinding()
        XCTAssertEqual(page.controller.state.confirmingPlatform, "taobao")
        let router = scene.rig.router
        let original = router.path.map(\.id)
        let resume: @MainActor () -> Void
        switch cover {
        case .help:
            router.open(RouteRequest(route: "Help", from: .inApp))
            let help = try XCTUnwrap(router.path.last)
            XCTAssertEqual(help.route, "Help")
            resume = { router.close(help) }
        case .background:
            scene.rig.trade.sceneChanged(active: false)
            resume = { scene.rig.trade.sceneChanged(active: true) }
        }
        XCTAssertFalse(scene.rig.trade.isPageVisible(page.destination.id))
        let covered = router.path.map(\.id)
        WalletStubProtocol.release(binding, with: .envelope(code: 30153, data: "{}", headers: [:]))
        await authResetWait { page.controller.state.confirmingPlatform == nil }
        XCTAssertNil(page.controller.state.confirmingPlatform, "必须在授权页不可见期间收到绑定结果")
        XCTAssertFalse(scene.rig.trade.isPageVisible(page.destination.id))
        XCTAssertEqual(router.path.map(\.id), covered, "授权回包不能打断用户当前页面")
        scene.assertNoReplay()

        resume()
        await page.canvas.pump()
        XCTAssertTrue(scene.rig.trade.isPageVisible(page.destination.id))
        XCTAssertEqual(router.path.map(\.id), original)
        try assertBlocked(page)
        // 模拟停用前已经排队的【去授权】事件，执行器本身也应拦住。
        page.controller.authorize("taobao")
        XCTAssertNil(page.controller.state.busyPlatform)
        await page.canvas.pump()
        XCTAssertEqual(router.path.map(\.id), original)
        scene.assertNoReplay()
    }

    private func assertBlocked(_ page: AuthConfirmationScene.Page) throws {
        let row = try XCTUnwrap(page.controller.state.rows.first { $0.platform == "taobao" })
        XCTAssertTrue(row.blocked, "绑定返回 30153 后不能恢复去授权入口")
        XCTAssertFalse(row.authorized)
        XCTAssertFalse(row.canAuthorize)
        XCTAssertNil(page.controller.state.busyPlatform)
        XCTAssertNotNil(page.node("blocked.taobao"))
        XCTAssertEqual(page.node("contact.taobao")?.isButton, true)
        XCTAssertNil(page.node("authorize.taobao"))
        XCTAssertNil(page.node("purpose.taobao"))
        XCTAssertNotNil(page.node("authorize.pdd"), "停用只影响返回 30153 的平台")
    }
}

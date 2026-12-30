import Combine
@testable import Couli
import Purchase
import Router
import Trade
import UIKit
import XCTest

/// BR-ID-17。生命周期以真实路由为界，确认以已经发出 bindUnion 为界，不凭切后台或某一次点击推断。
@MainActor
final class AuthManageConfirmationTests: XCTestCase {
    private typealias Stub = AuthConfirmationStub
    private typealias Network = WalletStubProtocol

    private func makeScene() throws -> AuthConfirmationScene {
        try A11yTree.enable(self)
        let scene = try AuthConfirmationScene()
        addTeardownBlock { @MainActor in await scene.finish() }
        return scene
    }

    func testOnlySubmittedCredentialShowsConfirmationAndListDeterminesFinalState() async throws {
        let scene = try makeScene()
        let page = try await scene.open()
        scene.assertNoReplay(attempts: 0)
        let url = try await scene.requestURL()
        await page.canvas.pump()
        try page.assertBusy(confirming: false)
        let start = try await scene.startWeb(url)
        await page.canvas.pump()
        try page.assertBusy(confirming: false)
        XCTAssertEqual(Stub.count(Stub.bind), 0)
        // 系统授权窗口不一定带来 scenePhase 切换。只由真实回跳使本次授权变为确认中。
        let bind = try await scene.submit(start)
        await page.canvas.pump()
        try page.assertBusy(confirming: true)
        XCTAssertEqual(page.controller.state.rows.first?.authorized, false, "不能由回跳推断授权成功")
        Stub.install(listReply: .hold)
        Network.release(bind, with: Stub.bound)
        let read = try await Stub.held(Stub.list, number: 2)
        await page.canvas.pump()
        XCTAssertNil(page.node("authorize.taobao"), "重读未完成前不能再发起")
        // BR-ID-17 允许显示 POST 的真实结果。最新列表若已失效，仍须用它覆盖先前结果。
        page.controller.authorize("taobao")
        await page.canvas.pump()
        scene.assertNoReplay()
        Network.release(read, with: Stub.rows("invalid"))
        await authResetWait { page.controller.state.phase == .content }
        await page.canvas.pump()
        try page.assertReady()
        scene.assertNoReplay()
        XCTAssertEqual(Stub.count(Stub.list), 2)
    }

    func testPoppingAndReopeningKeepsConfirmationAndSuccessRefreshesNewPageOnce() async throws {
        let scene = try makeScene()
        try await scene.open()
        let bind = try await scene.beginBinding()
        scene.pop()
        let reopened = try await scene.open()
        try reopened.assertBusy(confirming: true)
        // 即使旧的按钮事件迟到，执行器也必须独立阻止重复提交。
        reopened.controller.authorize("taobao")
        await reopened.canvas.pump()
        scene.assertNoReplay()
        let reads = Stub.count(Stub.list)
        Stub.install(listReply: Stub.rows("active"))
        Network.release(bind, with: Stub.bound)
        try await reopened.assertAuthorized()
        XCTAssertEqual(Stub.count(Stub.list), reads + 1)
        scene.assertNoReplay()
    }

    func testExpiredResultOnPoppedOriginCannotRecoverOrLaunchAgainAfterReopening() async throws {
        let scene = try makeScene()
        try await scene.open()
        let bind = try await scene.beginBinding()
        scene.pop()
        let reopened = try await scene.open()
        try reopened.assertBusy(confirming: true)
        Network.release(bind, with: .envelope(code: 30104, data: "{}", headers: [:]))
        let restored = await reopened.canvas.wait { $0.contains { $0.id == "authManage.authorize.taobao" } }
        XCTAssertTrue(restored, "过期确认结束，下一次取授权信息必须等用户再点")
        try reopened.assertReady()
        scene.assertNoReplay()
        _ = try await scene.requestURL(number: 2)
        XCTAssertEqual(Stub.count(Stub.url), 2)
        XCTAssertEqual(Stub.count(Stub.bind), 1)
    }

    func testResultWithNoManageRouteDoesNotResumeRecoveryOrReplayAnOldNotice() async throws {
        let scene = try makeScene()
        try await scene.open()
        let bind = try await scene.beginBinding()
        scene.pop()
        Network.release(bind, with: .envelope(code: 30104, data: #"{"reason":"credential_invalid"}"#, headers: [:]))
        await authResetDrain()
        scene.assertNoReplay()
        let reopened = try await scene.open()
        try reopened.assertReady()
        XCTAssertNil(reopened.node("notice"))
        XCTAssertNil(reopened.controller.state.toast)
        scene.assertNoReplay()
    }

    func testPoppingBeforeURLReturnsDiscardsResponseWithoutStartingConfirmation() async throws {
        let scene = try makeScene()
        try await scene.open()
        let url = try await scene.requestURL()
        scene.pop()
        let reopened = try await scene.open()
        try reopened.assertReady()
        Stub.releaseURL(url, number: 1)
        await reopened.canvas.pump()
        XCTAssertEqual(Stub.count(Stub.url), 1)
        XCTAssertEqual(Stub.count(Stub.bind), 0)
        XCTAssertTrue(scene.web.launcher.starts.isEmpty)
        try reopened.assertReady()
    }

    func testPoppingWebSessionBeforeCallbackCancelsItAndDropsLateCallback() async throws {
        let scene = try makeScene()
        try await scene.open()
        let url = try await scene.requestURL()
        let start = try await scene.startWeb(url)
        scene.pop()
        let reopened = try await scene.open()
        await authResetWait { start.session?.cancelCount == 1 }
        XCTAssertEqual(start.session?.cancelCount, 1)
        start.completion(AuthResetStub.callback, nil)
        await reopened.canvas.pump()
        try reopened.assertReady()
        XCTAssertEqual(Stub.count(Stub.bind), 0)
        XCTAssertEqual(Stub.count(Stub.url), 1)
        XCTAssertEqual(scene.web.launcher.starts.count, 1)
    }

    func testLateAccountAResponseCannotRefreshOrSettleAccountBConfirmation() async throws {
        let scene = try makeScene()
        try await scene.open()
        let first = try await scene.beginBinding()
        scene.pop()
        try scene.switchAccount()
        let secondPage = try await scene.open()
        try secondPage.assertReady()
        let second = try await scene.beginBinding(number: 2)
        let reads = Stub.count(Stub.list)
        Network.release(first, with: Stub.bound)
        await secondPage.canvas.pump()
        XCTAssertEqual(Stub.count(Stub.list), reads, "A 迟到的结果不能触发 B 的列表刷新")
        try secondPage.assertBusy(confirming: true)
        Stub.install(listReply: Stub.rows("active"))
        Network.release(second, with: Stub.bound)
        try await secondPage.assertAuthorized()
        XCTAssertEqual(Stub.count(Stub.list), reads + 1)
        scene.assertNoReplay(attempts: 2)
    }

    func testCoveredPageReceivesNoDelayedConflictNoticeOrRecovery() async throws {
        let scene = try makeScene()
        let page = try await scene.open()
        let bind = try await scene.beginBinding()
        let router = scene.rig.router
        router.open(RouteRequest(route: "Help", from: .inApp))
        let help = try XCTUnwrap(router.path.last)
        XCTAssertEqual(help.route, "Help")
        XCTAssertFalse(scene.rig.trade.isPageVisible(page.destination.id))
        let trace = AuthResetTrace()
        let observer = page.controller.$state.compactMap(\.toast).sink { trace.entries.append($0.key) }
        defer { observer.cancel() }
        Network.release(bind, with: .envelope(code: 30151, data: "{}", headers: [:]))
        await authResetWait { page.controller.state.busyPlatform == nil }
        await page.canvas.pump()
        XCTAssertNil(page.node("notice"))
        router.close(help)
        await page.canvas.pump()
        XCTAssertTrue(scene.rig.trade.isPageVisible(page.destination.id))
        try page.assertReady()
        XCTAssertNil(page.node("notice"))
        XCTAssertTrue(trace.entries.isEmpty, "被其他页面盖住时只更新状态，不生成轻提示")
        scene.assertNoReplay()
    }
}

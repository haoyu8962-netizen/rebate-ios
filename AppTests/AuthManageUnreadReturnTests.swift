import Combine
@testable import Couli
import Purchase
import Router
import SwiftUI
import Trade
import UIKit
import XCTest

/// BR-ID-17。栈内有授权管理页 A、B，B 已打开拼多多，回前台后的列表回查还没成功就退出。
/// A 主动重读至多一次，只按服务端结果显示。B 没有打开过外部平台时，A 不多读。
/// 「主动重读」按 A 进入加载的次数算。读接口断连会自动重试一次，一次重读最多两个 HTTP 请求。
@MainActor
final class AuthManageUnreadReturnTests: XCTestCase {
    private typealias Stub = AuthConfirmationStub
    private typealias Page = AuthConfirmationScene.Page
    private typealias Reply = WalletStubProtocol.Reply

    private struct Pair {
        let scene: AuthConfirmationScene
        let lower: Page
        let upper: Page
        let jump: PddOpenProbe
        /// A 从两页就绪起每次进入加载记一条。
        let lowerLoads: AuthResetTrace
        let watch: AnyCancellable
    }

    /// B 退出时，回查停在哪一步。
    private enum Unread {
        case held
        case retryHeld
        case serverError
        case disconnected
    }

    // MARK: - 已打开拼多多，回查没有成功

    func testLeavingDuringReadLetsLowerPageConfirmOnce() async throws {
        try await checkConfirmed(after: .held)
    }

    /// 首次断连，自动重试仍在途。
    func testLeavingDuringAutomaticRetryLetsLowerPageConfirmOnce() async throws {
        try await checkConfirmed(after: .retryHeld)
    }

    func testLeavingAfterServerErrorLetsLowerPageConfirmOnce() async throws {
        try await checkConfirmed(after: .serverError)
    }

    /// 首次与自动重试都断连。
    func testLeavingAfterDisconnectLetsLowerPageConfirmOnce() async throws {
        try await checkConfirmed(after: .disconnected)
    }

    private func checkConfirmed(after unread: Unread) async throws {
        let pair = try await openPair()
        try await jumpAndReturn(pair, unread: unread)
        let sent = Stub.count(Stub.list)
        PddReturnStub.install(list: PddReturnStub.rows("active"))
        try closeUpper(pair)
        let active = pair.lower.config.texts.text(PurchaseKeys.manageAuthorized)
        let shown = await pair.lower.canvas.wait {
            $0.contains { $0.id == "authManage.status.pdd" && $0.label.contains(active) }
        }
        XCTAssertTrue(shown, "应显示服务端已确认的授权")
        XCTAssertEqual(row(pair.lower)?.authorized, true)
        XCTAssertNil(pair.lower.node("authorize.pdd"))
        XCTAssertNotNil(pair.lower.node("authorize.taobao"), "其他平台不受影响")
        await drainPastRetry()
        XCTAssertEqual(pair.lowerLoads.entries.count, 1)
        XCTAssertEqual(Stub.count(Stub.list), sent + 1)
        try await assertNoMoreReads(pair)
    }

    /// 外跳和 B 未结算的回查都不是授权证据。
    func testLowerPageStaysUnauthorizedWhenServerDoesNotConfirm() async throws {
        let pair = try await openPair()
        try await jumpAndReturn(pair, unread: .held)
        let request = try XCTUnwrap(WalletStubProtocol.heldIds.first)
        let sent = Stub.count(Stub.list)
        PddReturnStub.install(list: PddReturnStub.rows("unbound"))
        try closeUpper(pair)
        // B 已退出，它的迟到结果不能替 A 下结论。
        WalletStubProtocol.release(request, with: PddReturnStub.rows("active"))
        await authResetWait { pair.lowerLoads.entries.count == 1 && pair.lower.controller.state.phase == .content }
        await drainPastRetry()
        await pair.lower.canvas.pump()
        XCTAssertEqual(pair.lowerLoads.entries.count, 1, "A 要向服务端确认一次")
        XCTAssertEqual(Stub.count(Stub.list), sent + 1)
        try assertUnauthorized(pair.lower)
        try await assertNoMoreReads(pair)
    }

    /// A 的重读也断网。自动重试属于同一次重读，之后不再循环。
    func testLowerPageReadFailureNeitherGuessesNorLoops() async throws {
        let pair = try await openPair()
        try await jumpAndReturn(pair, unread: .disconnected)
        let sent = Stub.count(Stub.list)
        PddReturnStub.install(list: .disconnect)
        try closeUpper(pair)
        await authResetWait { pair.lower.controller.state.phase == .error }
        await drainPastRetry()
        XCTAssertEqual(pair.lower.controller.state.phase, .error, "A 读取失败要如实显示")
        XCTAssertEqual(pair.lowerLoads.entries.count, 1)
        XCTAssertEqual(Stub.count(Stub.list), sent + 2, "一次重读，断连后自动重试一次")
        XCTAssertEqual(row(pair.lower)?.authorized, false)
        assertOneJump(pair)
    }

    // MARK: - 没有打开外部平台

    func testLeavingAfterPlainReadFailureDoesNotReadAgain() async throws {
        let pair = try await openPair()
        PddReturnStub.install(list: .envelope(code: 50001, data: "{}", headers: [:]))
        pair.upper.controller.load()
        await authResetWait { pair.upper.controller.state.phase == .error }
        XCTAssertEqual(pair.upper.controller.state.phase, .error)
        try await assertLeavingDoesNotRead(pair, opened: 0)
    }

    /// 取授权地址时切过后台，许可作废，执行器在外跳前停止。B 自己可以重读，但不能让 A 也读。
    func testLeavingAfterStoppedLaunchDoesNotReadAgain() async throws {
        let pair = try await openPair()
        PddReturnStub.install(list: PddReturnStub.rows("unbound"), url: .hold)
        pair.upper.controller.authorize("pdd")
        let address = try await Stub.held(PddReturnStub.url, number: 1)
        toggleScene(pair)
        WalletStubProtocol.release(address, with: PddReturnStub.address)
        await authResetWait { pair.upper.controller.state.busyPlatform == nil }
        XCTAssertNil(pair.upper.controller.state.busyPlatform)
        PddReturnStub.install(list: .hold)
        toggleScene(pair)
        await authResetDrain()
        try await assertLeavingDoesNotRead(pair, opened: 0)
    }

    /// 系统没有拉起任何 App。
    func testLeavingAfterRefusedLaunchDoesNotReadAgain() async throws {
        let pair = try await openPair(accepts: false)
        pair.upper.controller.authorize("pdd")
        await authResetWait { pair.jump.opened.count == 1 && pair.upper.controller.state.busyPlatform == nil }
        XCTAssertNil(pair.upper.controller.state.busyPlatform)
        toggleScene(pair)
        await authResetDrain()
        try await assertLeavingDoesNotRead(pair, opened: 1)
    }

    private func assertLeavingDoesNotRead(_ pair: Pair, opened: Int) async throws {
        XCTAssertEqual(pair.jump.opened.count, opened)
        let sent = Stub.count(Stub.list)
        PddReturnStub.install(list: PddReturnStub.rows("active"))
        try closeUpper(pair)
        await drainPastRetry()
        XCTAssertEqual(pair.lowerLoads.entries, [], "没有打开外部平台，A 不应重读")
        XCTAssertEqual(Stub.count(Stub.list), sent)
        try assertUnauthorized(pair.lower)
    }

    // MARK: - 旧账号

    func testAccountSwitchBeforeLeavingCannotReadForOldPage() async throws {
        let pair = try await openPair()
        try await jumpAndReturn(pair, unread: .held)
        PddReturnStub.install(list: PddReturnStub.rows("active"))
        let sent = Stub.count(Stub.list)
        try pair.scene.switchAccount()
        pair.scene.rig.router.close(pair.upper.destination)
        pair.upper.canvas.close()
        await drainPastRetry()
        XCTAssertEqual(Stub.count(Stub.list), sent, "旧页面不能用新账号重读")
        try await assertOldPageRevoked(pair)
    }

    func testAccountSwitchDuringLowerReadDropsOldResult() async throws {
        let pair = try await openPair()
        try await jumpAndReturn(pair, unread: .serverError)
        let sent = Stub.count(Stub.list)
        PddReturnStub.install(list: .hold)
        try closeUpper(pair)
        let request = try await Stub.held(Stub.list, number: sent + 1)
        try pair.scene.switchAccount()
        WalletStubProtocol.release(request, with: PddReturnStub.rows("active"))
        await drainPastRetry()
        XCTAssertEqual(Stub.count(Stub.list), sent + 1)
        try await assertOldPageRevoked(pair)
    }

    /// 旧页面清空，新账号另开的页面只有自己的首次读取，也不继承旧账号的外跳。
    private func assertOldPageRevoked(_ pair: Pair) async throws {
        XCTAssertTrue(pair.lower.controller.revoked)
        XCTAssertNotEqual(row(pair.lower)?.authorized, true)
        PddReturnStub.install(list: PddReturnStub.rows("unbound"))
        let sent = Stub.count(Stub.list)
        pair.scene.pop()
        let next = try await pair.scene.open()
        let shown = await next.canvas.wait { $0.contains { $0.id == "authManage.authorize.pdd" } }
        XCTAssertTrue(shown)
        await drainPastRetry()
        XCTAssertEqual(Stub.count(Stub.list), sent + 1)
        try assertUnauthorized(next)
        assertOneJump(pair)
    }
}

// MARK: - 步骤与核对

private extension AuthManageUnreadReturnTests {
    /// A、B 依次入栈，两页都已读到未授权。
    private func openPair(accepts: Bool = true) async throws -> Pair {
        try A11yTree.enable(self)
        let jump = try PddOpenProbe.installed(for: self, accepts: accepts)
        let scene = try AuthConfirmationScene()
        addTeardownBlock { @MainActor in await scene.finish() }
        PddReturnStub.install(list: PddReturnStub.rows("unbound"))
        let lower = try await scene.open()
        try await assertReady(lower)
        let destination = try scene.rig.openManageRoute()
        let config = scene.rig.trade.authManagePage(destination, webCode: scene.web.authorizer)
        let canvas = A11yCanvas(AnyView(NavigationStack { AuthManageScreen(config: config) }), width: 320)
        addTeardownBlock { @MainActor in canvas.close() }
        let upper = Page(destination: destination, config: config, canvas: canvas)
        try await assertReady(upper)
        XCTAssertEqual(scene.rig.router.path.map(\.id), [lower.destination.id, destination.id])
        XCTAssertEqual(lower.controller.state.phase, .content)
        let loads = AuthResetTrace()
        let watch = lower.controller.$state.map(\.phase).removeDuplicates().dropFirst()
            .filter { $0 == .loading }
            .sink { loads.entries.append($0.rawValue) }
        return Pair(scene: scene, lower: lower, upper: upper, jump: jump, lowerLoads: loads, watch: watch)
    }

    /// B 打开拼多多再回前台，停在 `unread` 指定的一步。
    private func jumpAndReturn(_ pair: Pair, unread: Unread) async throws {
        let sent = Stub.count(Stub.list)
        let controller = pair.upper.controller
        controller.authorize("pdd")
        await authResetWait { pair.jump.opened.count == 1 && controller.state.busyPlatform == nil }
        XCTAssertEqual(pair.jump.opened, [PddOpenProbe.address])
        XCTAssertEqual(Stub.count(Stub.list), sent, "离开 App 之前不读取结果")
        let reply: Reply = switch unread {
        case .held, .retryHeld: .hold
        case .serverError: .envelope(code: 50001, data: "{}", headers: [:])
        case .disconnected: .disconnect
        }
        PddReturnStub.install(list: reply)
        toggleScene(pair)
        switch unread {
        case .held:
            _ = try await Stub.held(Stub.list, number: sent + 1)
        case .retryHeld:
            let first = try await Stub.held(Stub.list, number: sent + 1)
            WalletStubProtocol.release(first, with: .disconnect)
            _ = try await Stub.held(Stub.list, number: sent + 2)
        case .serverError, .disconnected:
            await authResetWait { Stub.count(Stub.list) > sent && controller.state.phase == .error }
            XCTAssertEqual(controller.state.phase, .error)
            XCTAssertEqual(Stub.count(Stub.list), sent + (unread == .disconnected ? 2 : 1))
        }
        XCTAssertNotEqual(controller.state.phase, .content, "前提是 B 的回查还没成功")
        XCTAssertEqual(pair.lowerLoads.entries, [], "A 被盖住时不读取")
    }

    private func toggleScene(_ pair: Pair) {
        pair.scene.rig.trade.sceneChanged(active: false)
        pair.scene.rig.trade.sceneChanged(active: true)
    }

    private func closeUpper(_ pair: Pair) throws {
        pair.scene.rig.router.close(pair.upper.destination)
        pair.upper.canvas.close()
        XCTAssertEqual(pair.scene.rig.router.path.map(\.id), [pair.lower.destination.id])
        XCTAssertTrue(pair.scene.rig.trade.isPageVisible(pair.lower.destination.id))
    }

    /// 断连后的自动重试退避 500 毫秒，一次收敛等待约 400 毫秒，等三次才能看出有没有多余请求。
    private func drainPastRetry() async {
        for _ in 0..<3 {
            await authResetDrain()
        }
    }

    private func row(_ page: Page) -> AuthManageRow? {
        page.controller.state.rows.first { $0.platform == "pdd" }
    }

    private func assertReady(_ page: Page, line: UInt = #line) async throws {
        let shown = await page.canvas.wait { $0.contains { $0.id == "authManage.authorize.pdd" } }
        XCTAssertTrue(shown, "前提是页面显示去授权", line: line)
        try assertUnauthorized(page, line: line)
    }

    private func assertUnauthorized(_ page: Page, line: UInt = #line) throws {
        XCTAssertEqual(row(page)?.authorized, false, line: line)
        let action = try XCTUnwrap(page.node("authorize.pdd"), line: line)
        XCTAssertFalse(action.traits.contains(.notEnabled), line: line)
        let status = try XCTUnwrap(page.node("status.pdd"), line: line)
        XCTAssertTrue(status.label.contains(page.config.texts.text(PurchaseKeys.manageUnauthorized)), line: line)
    }

    /// 已确认后再被盖住或切后台，没有新的授权动作就不再读取。
    private func assertNoMoreReads(_ pair: Pair) async throws {
        let sent = Stub.count(Stub.list)
        let router = pair.scene.rig.router
        router.open(RouteRequest(route: "Help", from: .inApp))
        let help = try XCTUnwrap(router.path.last)
        XCTAssertEqual(help.route, "Help")
        router.close(help)
        toggleScene(pair)
        await drainPastRetry()
        XCTAssertEqual(Stub.count(Stub.list), sent, "没有新的授权动作，不再读取")
        assertOneJump(pair)
    }

    private func assertOneJump(_ pair: Pair) {
        XCTAssertEqual(Stub.count(PddReturnStub.url), 1, "不重新取授权地址")
        XCTAssertEqual(pair.jump.opened.count, 1, "不重复外跳")
        pair.scene.assertNoReplay(attempts: 0)
    }
}

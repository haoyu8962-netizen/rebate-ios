import Combine
@testable import Couli
import Purchase
import Router
import SwiftUI
import Trade
import UIKit
import XCTest

/// BR-ID-17。导航栈里有两个授权管理页，上面的 B 收到绑定结果。回到 A 时显示最新结果，不能只结束等待。
@MainActor
final class AuthManageTwoPagesTests: XCTestCase {
    private typealias Stub = AuthConfirmationStub
    private typealias Page = AuthConfirmationScene.Page

    /// 绑定由哪一页提交。两种情况都由可见的 B 处理结果。
    private enum Origin {
        case covered
        case visible
    }

    private struct Pair {
        let scene: AuthConfirmationScene
        let lower: Page
        let upper: Page
        let binding: Int
    }

    func testReturningShowsAuthorizedAfterUpperPageBinds() async throws {
        try await checkAuthorized(from: .visible)
    }

    func testReturningShowsAuthorizedAfterUpperPageFinishesLowerPageBinding() async throws {
        try await checkAuthorized(from: .covered)
    }

    func testReturningShowsBlockedAfterUpperPageGets30153() async throws {
        try await checkBlocked(from: .visible)
    }

    func testReturningShowsBlockedAfterUpperPageGets30153ForLowerPageBinding() async throws {
        try await checkBlocked(from: .covered)
    }

    private func checkAuthorized(from origin: Origin) async throws {
        let pair = try await confirming(from: origin)
        Stub.install(listReply: Stub.rows("active"))
        WalletStubProtocol.release(pair.binding, with: Stub.bound)
        try await pair.upper.assertAuthorized()
        try await returnToLower(pair)
        try await pair.lower.assertAuthorized()
        let row = try XCTUnwrap(pair.lower.controller.state.rows.first { $0.platform == "taobao" })
        XCTAssertTrue(row.authorized)
        XCTAssertNil(pair.lower.controller.state.busyPlatform)
        XCTAssertNotNil(pair.lower.node("authorize.pdd"), "其他平台不受影响")
        pair.scene.assertNoReplay()
    }

    private func checkBlocked(from origin: Origin) async throws {
        let pair = try await confirming(from: origin)
        Stub.install(listReply: Stub.rows("blocked"))
        WalletStubProtocol.release(pair.binding, with: .envelope(code: 30153, data: "{}", headers: [:]))
        try await assertBlocked(pair.upper)
        try await returnToLower(pair)
        try await assertBlocked(pair.lower)
        pair.scene.assertNoReplay()
    }

    /// A、B 依次入栈，绑定已提交且未返回，两页都在等待确认。
    private func confirming(from origin: Origin) async throws -> Pair {
        try A11yTree.enable(self)
        let scene = try AuthConfirmationScene()
        addTeardownBlock { @MainActor in await scene.finish() }
        let lower = try await scene.open()
        try lower.assertReady()
        var submitted: Int?
        if origin == .covered {
            submitted = try await scene.beginBinding()
        }
        let upper = try await openUpper(scene)
        XCTAssertNotEqual(upper.destination.id, lower.destination.id)
        XCTAssertEqual(scene.rig.router.path.map(\.id), [lower.destination.id, upper.destination.id])
        XCTAssertTrue(scene.rig.trade.isPageVisible(upper.destination.id))
        XCTAssertFalse(scene.rig.trade.isPageVisible(lower.destination.id))
        if origin == .visible {
            try upper.assertReady()
            upper.controller.authorize("taobao")
            let url = try await Stub.held(Stub.url, number: 1)
            submitted = try await scene.submit(scene.startWeb(url))
        }
        let binding = try XCTUnwrap(submitted)
        for page in [lower, upper] {
            XCTAssertEqual(page.controller.state.confirmingPlatform, "taobao", "前提是两页都在等待同一笔确认")
        }
        return Pair(scene: scene, lower: lower, upper: upper, binding: binding)
    }

    /// 夹具只管理一个页面，B 用同一套路由、AppTrade 和授权器另行挂载。
    private func openUpper(_ scene: AuthConfirmationScene) async throws -> Page {
        let destination = try scene.rig.openManageRoute()
        let config = scene.rig.trade.authManagePage(destination, webCode: scene.web.authorizer)
        let canvas = A11yCanvas(AnyView(NavigationStack { AuthManageScreen(config: config) }), width: 320)
        addTeardownBlock { @MainActor in canvas.close() }
        let ready = await canvas.wait { $0.contains { $0.id == "authManage.status.taobao" } }
        XCTAssertTrue(ready)
        return Page(destination: destination, config: config, canvas: canvas)
    }

    private func returnToLower(_ pair: Pair) async throws {
        let (scene, lower, upper) = (pair.scene, pair.lower, pair.upper)
        await authResetWait { lower.controller.state.confirmingPlatform == nil }
        XCTAssertNil(lower.controller.state.confirmingPlatform)
        XCTAssertFalse(scene.rig.trade.isPageVisible(lower.destination.id), "结果必须在 A 被盖住时到达")
        XCTAssertNil(lower.controller.state.toast)
        scene.rig.router.close(upper.destination)
        upper.canvas.close()
        XCTAssertEqual(scene.rig.router.path.map(\.id), [lower.destination.id])
        XCTAssertTrue(scene.rig.trade.isPageVisible(lower.destination.id))
    }

    private func assertBlocked(_ page: Page) async throws {
        let shown = await page.canvas.wait { $0.contains { $0.id == "authManage.blocked.taobao" } }
        XCTAssertTrue(shown, "应显示该平台已停用")
        let row = try XCTUnwrap(page.controller.state.rows.first { $0.platform == "taobao" })
        XCTAssertTrue(row.blocked)
        XCTAssertFalse(row.canAuthorize)
        XCTAssertNil(page.controller.state.busyPlatform)
        XCTAssertEqual(page.node("contact.taobao")?.isButton, true)
        XCTAssertNil(page.node("authorize.taobao"))
        XCTAssertNotNil(page.node("authorize.pdd"), "其他平台不受影响")
    }
}

// MARK: - 拼多多授权跳转

/// 拼多多没有绑定回包，只能在 B 回到前台后由服务端列表确认。A 不能停在旧状态，也不能反复读取。
extension AuthManageTwoPagesTests {
    private struct Jumped {
        let scene: AuthConfirmationScene
        let lower: Page
        let upper: Page
        let jump: ExternalOpenProbe
        /// B 确认结束时已发出的列表读取次数。
        let reads: Int
    }

    func testReturningShowsPddAuthorizedAfterUpperPageConfirmsJump() async throws {
        let pair = try await jumpAndConfirm(listReply: PddJumpStub.rows("active"))
        try await assertPddAuthorized(pair.upper)
        try await returnAfterJump(pair)
        try await assertPddAuthorized(pair.lower)
        XCTAssertNotNil(pair.lower.node("authorize.taobao"), "其他平台不受影响")
        try await assertReadsSettled(pair)
    }

    /// 系统拉起的回调晚于回前台通知，B 改由回调触发确认。
    func testReturningShowsPddAuthorizedWhenLaunchCallbackArrivesAfterForeground() async throws {
        let pair = try await jumpAndConfirm(listReply: PddJumpStub.rows("active"), lateCallback: true)
        try await assertPddAuthorized(pair.upper)
        try await returnAfterJump(pair)
        try await assertPddAuthorized(pair.lower)
        try await assertReadsSettled(pair)
    }

    func testReturningShowsPddBlockedAfterUpperPageConfirmsJump() async throws {
        let pair = try await jumpAndConfirm(listReply: PddJumpStub.rows("blocked"))
        XCTAssertEqual(pddRow(pair.upper)?.blocked, true)
        try await returnAfterJump(pair)
        let shown = await pair.lower.canvas.wait { $0.contains { $0.id == "authManage.blocked.pdd" } }
        XCTAssertTrue(shown, "应显示服务端确认的停用状态")
        XCTAssertEqual(pddRow(pair.lower)?.canAuthorize, false)
        XCTAssertNil(pair.lower.node("authorize.pdd"))
        try await assertReadsSettled(pair)
    }

    /// 外跳成功不等于已授权。服务端仍答未绑定时，两页都保留入口。
    func testReturningKeepsPddUnauthorizedWhenServerDoesNotConfirm() async throws {
        let pair = try await jumpAndConfirm(listReply: PddJumpStub.rows("unbound"))
        XCTAssertEqual(pddRow(pair.upper)?.authorized, false)
        try await returnAfterJump(pair)
        try await assertReadsSettled(pair)
        XCTAssertEqual(pddRow(pair.lower)?.authorized, false, "不能由外跳推断授权成功")
        let action = try XCTUnwrap(pair.lower.node("authorize.pdd"))
        XCTAssertFalse(action.traits.contains(.notEnabled))
    }

    func testReturningAfterFailedConfirmationNeitherGuessesNorLoops() async throws {
        let pair = try await jumpAndConfirm(listReply: .disconnect)
        XCTAssertEqual(pair.upper.controller.state.phase, .error)
        XCTAssertEqual(pair.reads, 4, "A、B 初次各读取一次，B 外跳返回后回查断连再试一次")
        let loads = AuthResetTrace()
        let watch = pair.lower.controller.$state.map(\.phase).removeDuplicates().dropFirst()
            .filter { $0 == .loading }.sink { loads.entries.append($0.rawValue) }
        defer { watch.cancel() }
        try await returnAfterJump(pair)
        await authResetDrain()
        XCTAssertEqual(Stub.count(Stub.list), pair.reads + 2, "A 必须重读一次，断连后网络层自动重试一次")
        await authResetDrain()
        XCTAssertEqual(Stub.count(Stub.list), pair.reads + 2, "读取失败不能自动循环")
        XCTAssertEqual(loads.entries.count, 1, "返回 A 只发起一次逻辑读取")
        XCTAssertEqual(pair.lower.controller.state.phase, .error, "A 断网必须结束加载并显示失败")
        XCTAssertEqual(pddRow(pair.lower)?.authorized, false)
        XCTAssertEqual([Stub.count(PddJumpStub.url), pair.jump.opened.count], [1, 1], "只取一次授权地址、只外跳一次")
    }

    // MARK: 步骤

    /// A、B 依次入栈，由 B 发起外跳，切后台再回来，等 B 的列表读取结束。
    private func jumpAndConfirm(
        listReply: WalletStubProtocol.Reply, lateCallback: Bool = false
    ) async throws -> Jumped {
        try A11yTree.enable(self)
        let jump = try ExternalOpenProbe.installed(for: self, holdsCallback: lateCallback)
        let scene = try AuthConfirmationScene()
        addTeardownBlock { @MainActor in await scene.finish() }
        PddJumpStub.install(listReply: PddJumpStub.rows("unbound"))
        // B 挂载时会隐藏 A 的窗口，A 的读屏内容要在打开 B 之前核对。
        let lower = try await scene.open()
        try await assertPddReady(lower, "A")
        let upper = try await openUpper(scene)
        try await assertPddReady(upper, "B")
        XCTAssertEqual(scene.rig.router.path.map(\.id), [lower.destination.id, upper.destination.id])
        for page in [lower, upper] {
            XCTAssertEqual(page.controller.state.phase, .content)
            XCTAssertEqual(pddRow(page)?.canAuthorize, true, "前提是两页同时在栈时都未授权")
        }
        let before = Stub.count(Stub.list)
        upper.controller.authorize("pdd")
        await authResetWait { jump.opened.count == 1 && (lateCallback || upper.controller.state.busyPlatform == nil) }
        XCTAssertEqual(jump.opened, [ExternalOpenProbe.address])
        XCTAssertEqual(Stub.count(Stub.list), before, "离开 App 之前不读取结果")

        scene.rig.trade.sceneChanged(active: false)
        PddJumpStub.install(listReply: listReply)
        scene.rig.trade.sceneChanged(active: true)
        if lateCallback {
            XCTAssertEqual(Stub.count(Stub.list), before)
            jump.releaseCallback()
        }
        await authResetWait {
            Stub.count(Stub.list) > before && upper.controller.state.phase != .loading
        }
        XCTAssertGreaterThan(Stub.count(Stub.list), before, "B 回来后要向服务端确认")
        XCTAssertTrue(scene.rig.trade.isPageVisible(upper.destination.id))
        XCTAssertFalse(scene.rig.trade.isPageVisible(lower.destination.id))
        await authResetDrain()
        let reads = Stub.count(Stub.list)
        XCTAssertLessThanOrEqual(reads, before + 2, "两页同时在栈时不能互相触发读取")
        return Jumped(scene: scene, lower: lower, upper: upper, jump: jump, reads: reads)
    }

    private func returnAfterJump(_ pair: Jumped) async throws {
        pair.scene.rig.router.close(pair.upper.destination)
        pair.upper.canvas.close()
        XCTAssertEqual(pair.scene.rig.router.path.map(\.id), [pair.lower.destination.id])
        XCTAssertTrue(pair.scene.rig.trade.isPageVisible(pair.lower.destination.id))
        await pair.lower.canvas.pump()
    }

    private func pddRow(_ page: Page) -> AuthManageRow? {
        page.controller.state.rows.first { $0.platform == "pdd" }
    }

    /// 页面可见时，读屏能读到未授权状态和可点的【去授权】。
    private func assertPddReady(_ page: Page, _ name: String, line: UInt = #line) async throws {
        let shown = await page.canvas.wait { $0.contains { $0.id == "authManage.authorize.pdd" } }
        XCTAssertTrue(shown, "前提是 \(name) 页显示去授权", line: line)
        let action = try XCTUnwrap(page.node("authorize.pdd"), line: line)
        XCTAssertTrue(action.isButton, line: line)
        XCTAssertFalse(action.traits.contains(.notEnabled), line: line)
        let status = try XCTUnwrap(page.node("status.pdd"), line: line)
        XCTAssertTrue(status.label.contains(page.config.texts.text(PurchaseKeys.manageUnauthorized)), line: line)
        XCTAssertEqual(pddRow(page)?.authorized, false, line: line)
    }

    private func assertPddAuthorized(_ page: Page, line: UInt = #line) async throws {
        let active = page.config.texts.text(PurchaseKeys.manageAuthorized)
        let shown = await page.canvas.wait {
            $0.contains { $0.id == "authManage.status.pdd" && $0.label.contains(active) }
        }
        XCTAssertTrue(shown, "应显示服务端已确认的授权", line: line)
        XCTAssertEqual(pddRow(page)?.authorized, true, line: line)
        XCTAssertNil(page.node("authorize.pdd"), line: line)
        XCTAssertNil(page.controller.state.busyPlatform, line: line)
    }

    /// 返回 A 最多补读一次。同步后再被盖住或切后台，都不重新读取。
    private func assertReadsSettled(_ pair: Jumped) async throws {
        await authResetDrain()
        let reads = Stub.count(Stub.list)
        XCTAssertLessThanOrEqual(reads, pair.reads + 1, "返回 A 最多再读一次")
        XCTAssertEqual(pair.lower.controller.state.phase, .content)
        let router = pair.scene.rig.router
        router.open(RouteRequest(route: "Help", from: .inApp))
        let help = try XCTUnwrap(router.path.last)
        XCTAssertEqual(help.route, "Help")
        router.close(help)
        pair.scene.rig.trade.sceneChanged(active: false)
        pair.scene.rig.trade.sceneChanged(active: true)
        await authResetDrain()
        XCTAssertEqual(Stub.count(Stub.list), reads, "没有新的授权动作，不再读取")
        XCTAssertEqual(Stub.count(PddJumpStub.url), 1, "不重新取授权地址")
        XCTAssertEqual(pair.jump.opened.count, 1, "不重复外跳")
        pair.scene.assertNoReplay(attempts: 0)
    }
}

/// 拼多多的本机应答。放在主线程隔离之外，应答闭包由网络线程调用。
private enum PddJumpStub {
    typealias Stub = AuthConfirmationStub
    static let url = "/v1/unions/pdd/auth-url"

    static func rows(_ status: String) -> WalletStubProtocol.Reply {
        Stub.success(#"{"items":[{"platform":"pdd","status":"\#(status)"}]}"#)
    }

    static func install(listReply: WalletStubProtocol.Reply) {
        let expiry = ISO8601DateFormatter().string(from: Date().addingTimeInterval(900))
        let plan = #"{"primary":{"type":"universal_link","value":"\#(ExternalOpenProbe.address)"},"#
            + #""fallbacks":[],"expire_at":"\#(expiry)"}"#
        let address = Stub.success(#"{"state":"P1","auth_jump":\#(plan)}"#)
        WalletStubProtocol.install { request in
            switch request.path {
            case Stub.list: listReply
            case url: address
            default: Stub.success("{}")
            }
        }
    }
}

/// 截住 `UIApplication.open`，记录地址并回答已拉起，不离开测试进程。其余外跳代码保持真实。
private final class ExternalOpenProbe: @unchecked Sendable {
    typealias Completion = @convention(block) (Bool) -> Void
    typealias Open = @convention(block) (AnyObject, NSURL, NSDictionary, Completion?) -> Void
    static let address = "https://auth.example.invalid/pdd?state=P1"
    private static let selector = NSSelectorFromString("openURL:options:completionHandler:")

    private let lock = NSLock()
    private let holdsCallback: Bool
    private var urls: [String] = []
    private var waiting: [Completion] = []
    private var original: IMP?

    private init(holdsCallback: Bool) {
        self.holdsCallback = holdsCallback
    }

    @MainActor
    static func installed(for test: XCTestCase, holdsCallback: Bool) throws -> ExternalOpenProbe {
        let probe = ExternalOpenProbe(holdsCallback: holdsCallback)
        test.addTeardownBlock { @MainActor in
            // 未放行的回调也要结束，不能留下永远挂起的外跳任务。
            probe.releaseCallback()
            await authResetDrain()
            probe.uninstall()
        }
        try probe.install()
        return probe
    }

    var opened: [String] {
        lock.withLock { urls }
    }

    func releaseCallback() {
        let callbacks = lock.withLock {
            defer { waiting = [] }
            return waiting
        }
        callbacks.forEach { $0(true) }
    }

    private func install() throws {
        let method = try XCTUnwrap(class_getInstanceMethod(UIApplication.self, Self.selector))
        let replacement: Open = { [weak self] _, url, _, completion in
            self?.receive(url.absoluteString ?? "", completion)
        }
        original = method_setImplementation(method, imp_implementationWithBlock(replacement))
    }

    private func uninstall() {
        guard let original, let method = class_getInstanceMethod(UIApplication.self, Self.selector) else { return }
        method_setImplementation(method, original)
        self.original = nil
    }

    private func receive(_ url: String, _ completion: Completion?) {
        let answersNow = lock.withLock {
            urls.append(url)
            if holdsCallback, let completion {
                waiting.append(completion)
            }
            return !holdsCallback
        }
        if answersNow {
            completion?(true)
        }
    }
}

@testable import Couli
import DesignSystem
import Purchase
import Router
import SwiftUI
import Trade
import UIKit
import XCTest

/// BR-ID-17、BR-ID-18。凭证已提交，失败在 App 不在前台时返回：许可已撤，不重取授权地址、不再拉起。
/// 本页仍在栈顶、仍是同一账号时，回前台按真实原因显示一次。期间被盖住、出栈或换号的都不补。
/// 授权页在真实导航栈里，场景变化先进 SwiftUI 环境，再由根视图转给 AppTrade，与 CouliApp 的次序相同。
@MainActor
final class AuthManageSceneFailureTests: XCTestCase {
    private typealias Stub = AuthConfirmationStub

    // MARK: - 同页、同账号

    func testFailureInBackgroundShowsOnceOnReturn() async throws {
        try await checkShownOnce(leaving: [.inactive, .background], returning: [.inactive, .active])
    }

    /// 通知中心、系统弹窗只到 inactive，许可同样已撤。
    func testFailureWhileInactiveShowsOnceOnReturn() async throws {
        try await checkShownOnce(leaving: [.inactive], returning: [.active])
    }

    /// 绑定冲突用授权管理页自己的句子，不带购买的后半句。
    func testConflictInBackgroundShowsOnceOnReturn() async throws {
        let purchase = AppSearchTexts().text("error.30151")
        XCTAssertFalse(purchase.isEmpty)
        try await checkShownOnce(
            .init(reply: .envelope(code: 30151, data: "{}", headers: [:]), key: "error.30151.auth_manage"),
            leaving: [.inactive, .background], returning: [.inactive, .active], excluding: purchase
        )
    }

    /// 提交后连接中断，确认没有结果。
    func testLostBindingResponseInBackgroundShowsOnceOnReturn() async throws {
        try await checkShownOnce(
            .init(reply: .disconnect, key: "state.timeout"),
            leaving: [.inactive, .background], returning: [.inactive, .active]
        )
    }

    private func checkShownOnce(
        _ failure: AuthSceneHost.Failure = .credentialInvalid, leaving: [ScenePhase], returning: [ScenePhase],
        excluding other: String? = nil
    ) async throws {
        let host = try await makeHost()
        host.failure = failure
        let page = try await host.openManage()
        try await host.failBinding(page, leaving: leaving)
        let path = host.router.path.map(\.id)

        await host.move(returning)
        let shown = await host.canvas.wait(3) { _ in host.notice != nil }
        XCTAssertEqual(host.pagePhases.last, .active, "前提是授权页自己也已回到前台")
        XCTAssertTrue(host.scene.rig.trade.isPageVisible(page.id))
        XCTAssertTrue(shown, "回到仍在栈顶的本页，要说明没有授权成功")
        XCTAssertEqual(host.notice?.label.contains(host.failureText), true)
        if let other {
            XCTAssertEqual(host.notice?.label.contains(other), false)
        }
        XCTAssertEqual(host.router.path.map(\.id), path, "留在原页")
        host.scene.assertNoReplay()
        try host.assertCanAuthorize(page)

        // 等它自己收起，再完整离开、返回一次。
        let hidden = await host.canvas.wait { _ in host.notice == nil }
        XCTAssertTrue(hidden, "提示会自动收起")
        await host.move(leaving + returning)
        await host.assertNoNotice("再次回到前台", announced: 1)
        host.scene.assertNoReplay()

        // 只有用户再点才取新地址。
        page.config.controller.authorize("taobao")
        _ = try await Stub.held(Stub.url, number: 2)
        XCTAssertEqual(Stub.count(Stub.bind), 1)
        XCTAssertEqual(host.scene.web.launcher.starts.count, 1)
    }

    // MARK: - 中间离开过本页

    /// 盖住本页的 Help 留到回前台后才关，或在后台里就已关掉，两种都算离开过。
    func testFailureIsDroppedOnceHelpCoversPageInBackground() async throws {
        for closesInBackground in [false, true] {
            let why = closesInBackground ? "Help 在后台里已关" : "Help 留到回前台"
            let host = try await makeHost()
            let page = try await host.openManage()
            try await host.failBinding(page, leaving: [.inactive, .background])
            host.router.open(RouteRequest(route: "Help", from: .inApp))
            let help = try XCTUnwrap(host.router.path.last)
            XCTAssertEqual(help.route, "Help")
            await host.canvas.pump()
            if closesInBackground {
                host.router.close(help)
                await host.canvas.pump()
            }
            await host.move([.inactive, .active])
            if !closesInBackground {
                XCTAssertFalse(host.scene.rig.trade.isPageVisible(page.id))
                await host.assertNoNotice(why + "，仍盖着")
                host.router.close(help)
            }
            await host.assertNoNotice(why)
            XCTAssertTrue(host.scene.rig.trade.isPageVisible(page.id), why)
            try host.assertCanAuthorize(page)
            host.scene.assertNoReplay()
            await host.finish()
        }
    }

    /// 本页在后台里出栈。同账号重开的页面，以及换号后旧页与新账号的页面，都不接这条提示。
    func testFailureIsDroppedAfterPopOrAccountSwitch() async throws {
        for switching in [false, true] {
            let why = switching ? "换号" : "出栈"
            let host = try await makeHost()
            let first = try await host.openManage()
            try await host.failBinding(first, leaving: [.inactive, .background])
            if switching {
                try host.scene.switchAccount()
            } else {
                host.router.close(first.destination)
            }
            await host.move([.inactive, .active])
            await host.assertNoNotice(why + "后回前台")
            if switching {
                XCTAssertTrue(first.config.controller.revoked, "旧账号的页面已作废")
                host.router.close(first.destination)
            }
            XCTAssertFalse(host.router.path.contains { $0.id == first.id })
            let closed = await host.canvas.wait { nodes in
                !nodes.contains { $0.id.hasPrefix("authManage.") }
            }
            XCTAssertTrue(closed, "重进前，旧的授权页已经退出导航栈")

            let next = try await host.openManage()
            XCTAssertNotEqual(next.id, first.id)
            await host.move([.inactive, .background, .inactive, .active])
            await host.assertNoNotice(why + "后重开的页面")
            try host.assertCanAuthorize(next)
            host.scene.assertNoReplay()
            await host.finish()
        }
    }

    private func makeHost() async throws -> AuthSceneHost {
        try A11yTree.enable(self)
        let host = try AuthSceneHost()
        addTeardownBlock { @MainActor in await host.finish() }
        return host
    }
}

// MARK: - 宿主

/// 沿用 AuthConfirmationScene 的真实 AppTrade、Router 与网络层，只把页面放进会随场景变化的导航栈。
@MainActor
private final class AuthSceneHost {
    typealias Stub = AuthConfirmationStub

    struct Page {
        let destination: RouteDestination
        let config: AuthManagePageConfig

        var id: UUID {
            destination.id
        }
    }

    /// 绑定请求的失败应答，以及页面应显示的文案。
    struct Failure {
        let reply: WalletStubProtocol.Reply
        let key: String

        @MainActor static let credentialInvalid = Failure(
            reply: .envelope(code: 30104, data: #"{"reason":"credential_invalid"}"#, headers: [:]),
            key: AuthManageController.authFailedKey
        )
    }

    var failure = Failure.credentialInvalid
    let scene: AuthConfirmationScene
    let canvas: A11yCanvas
    private let model: AuthSceneModel
    private let previousObserver: ((String) -> Void)?
    private var announcements: [String] = []
    private var finished = false

    init() throws {
        let scene = try AuthConfirmationScene()
        let model = AuthSceneModel()
        self.scene = scene
        self.model = model
        previousObserver = CouliStatusAnnouncer.observer
        canvas = A11yCanvas(
            AnyView(AuthSceneStage(model: model, router: scene.rig.router, trade: scene.rig.trade)), width: 320
        )
        CouliStatusAnnouncer.observer = { [weak self] in self?.announcements.append($0) }
    }

    func finish() async {
        guard !finished else { return }
        finished = true
        CouliStatusAnnouncer.observer = previousObserver
        canvas.close()
        await scene.finish()
        model.configs = [:]
    }

    var router: Router {
        scene.rig.router
    }

    /// 授权页自己的环境里依次出现过的场景状态。
    var pagePhases: [ScenePhase] {
        model.pagePhases
    }

    var notice: A11yNode? {
        A11yTree.node("authManage.notice", in: canvas.root)
    }

    var failureText: String {
        AppSearchTexts().text(failure.key)
    }

    func openManage() async throws -> Page {
        let destination = try scene.rig.openManageRoute()
        let config = scene.rig.trade.authManagePage(destination, webCode: scene.web.authorizer)
        model.configs[destination.id] = config
        let ready = await canvas.wait { nodes in
            config.controller.state.phase == .content && nodes.contains { $0.id == "authManage.authorize.taobao" }
        }
        XCTAssertTrue(ready, "前提是授权页已显示去授权，当前阶段 \(config.controller.state.phase)，列表读取 \(Stub.count(Stub.list)) 次")
        XCTAssertTrue(scene.rig.trade.isPageVisible(destination.id))
        XCTAssertEqual(model.pagePhases.last, .active, "前提是授权页读到前台")
        return Page(destination: destination, config: config)
    }

    /// 按系统给出的次序逐个切换，每一步都等界面更新完。
    func move(_ phases: [ScenePhase]) async {
        for phase in phases {
            model.phase = phase
            await canvas.pump(0.15)
        }
    }

    /// 前台提交凭证，离开前台后才收到失败。返回时失败已结算，仍停在离开后的场景状态。
    func failBinding(_ page: Page, leaving: [ScenePhase]) async throws {
        XCTAssertFalse(failureText.isEmpty)
        let controller = page.config.controller
        controller.authorize("taobao")
        let url = try await Stub.held(Stub.url, number: 1)
        let binding = try await scene.submit(scene.startWeb(url))
        XCTAssertEqual(controller.state.confirmingPlatform, "taobao")
        await move(leaving)
        XCTAssertEqual(model.pagePhases.last, leaving.last, "前提是授权页自己也已离开前台")
        XCTAssertFalse(scene.rig.trade.isPageVisible(page.id))
        WalletStubProtocol.release(binding, with: failure.reply)
        await authResetWait { controller.state.busyPlatform == nil }
        XCTAssertNil(controller.state.busyPlatform, "必须在离开前台期间收到结果")
        await assertNoNotice("离开前台期间")
        scene.assertNoReplay()
    }

    /// 持续看约 1 秒。播报次数用来发现一闪而过、没被采样到的提示。
    func assertNoNotice(_ why: String, announced: Int = 0, line: UInt = #line) async {
        let shown = await canvas.wait(1) { _ in self.notice != nil }
        XCTAssertFalse(shown, "\(why)：不显示提示", line: line)
        XCTAssertEqual(announcements.filter { $0.contains(failureText) }.count, announced, why, line: line)
    }

    func assertCanAuthorize(_ page: Page, line: UInt = #line) throws {
        let state = page.config.controller.state
        XCTAssertNil(state.busyPlatform, line: line)
        XCTAssertEqual(state.rows.first { $0.platform == "taobao" }?.authorized, false, line: line)
        let action = try XCTUnwrap(A11yTree.node("authManage.authorize.taobao", in: canvas.root), line: line)
        XCTAssertTrue(action.isButton, line: line)
        XCTAssertFalse(action.traits.contains(.notEnabled), line: line)
    }
}

@MainActor
private final class AuthSceneModel: ObservableObject {
    @Published var phase = ScenePhase.active
    var configs: [UUID: AuthManagePageConfig] = [:]
    var pagePhases: [ScenePhase] = []
}

private struct AuthSceneStage: View {
    @ObservedObject var model: AuthSceneModel
    @ObservedObject var router: Router
    let trade: AppTrade

    var body: some View {
        NavigationStack(path: router.primaryNavigation) {
            Color.clear
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: RouteDestination.self) { destination in
                    if let config = model.configs[destination.id] {
                        AuthManageScreen(config: config)
                            .background(AuthScenePhaseReader { model.pagePhases.append($0) })
                    } else {
                        Color.clear
                    }
                }
        }
        .onChange(of: model.phase) { trade.sceneChanged(active: $0 == .active) }
        .environment(\.scenePhase, model.phase)
    }
}

/// 只记录授权页所在位置读到的场景状态，用来区分夹具没接上与页面没显示。
private struct AuthScenePhaseReader: View {
    let record: @MainActor (ScenePhase) -> Void
    @Environment(\.scenePhase) private var scene

    var body: some View {
        Color.clear
            .onAppear { record(scene) }
            .onChange(of: scene) { record($0) }
    }
}

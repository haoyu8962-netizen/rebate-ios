import Clipboard
import Combine
@testable import Couli
import CouliNetwork
import Foundation
import Generated
import Login
import Privacy
import Product
import ProductSearch
import Purchase
import Router
import Trade
import UIKit
import XCTest

/// 真实 AppShare 与真实 AppTrade 的授权管理页。只有路由表开放 ProductShare，所以分享用一个测试 Router，
/// 它的导航栈原样同步给 AppTrade 观察的 Router，出栈时的 leave、前后台通知和共用的确认记录都走生产代码。
/// 只替换网络应答、系统授权窗口和 `UIApplication.open`。
@MainActor
final class ShareSystemBackFlow {
    typealias Stub = AuthConfirmationStub
    typealias Network = WalletStubProtocol
    static let shares = "/v1/shares"

    let app: MeAppFixture
    let platform: String
    let code: Int
    let router: Router
    let web = WebCodeAuthorizerRig()
    private(set) var origin: RouteDestination
    private(set) var page: ProductSharePageConfig
    private(set) var action: ShareAuthorizationReturn?
    private(set) var manage: AuthManagePageConfig?
    private let trade: AppTrade
    private let share: AppShare
    private let clipboard: AppClipboard
    private let detail: RouteDestination
    private let mirror: AnyCancellable
    private var top: RouteDestination?

    private static func card(_ platform: String) -> [String: Any] {
        var card = AuthResetRig.card
        card.removeValue(forKey: "link_id")
        card["platform"] = platform
        card["product_key"] = platform + ":milk"
        return card
    }

    init(_ fixture: MeAppFixture, platform: String) throws {
        app = fixture
        self.platform = platform
        code = platform == "pdd" ? 30111 : 30101
        let routing = fixture.routing
        var routes = AppRouting.routeTable
        routes[AppShare.route] = try XCTUnwrap(routes[AppShare.route]).withSinceIOS("0.0.0")
        let navigation = Router(
            routes: routes, pendingStore: PendingActionStore(backend: MemoryPendingBackend()),
            state: { routing.guardState }
        )
        router = navigation
        trade = AppTrade(
            network: fixture.network, config: fixture.config, privacy: routing.privacy, routing: routing,
            login: fixture.login, credentialsReadable: { fixture.runner.credentialsReadable }, track: { _, _ in }
        )
        // 与 AppSearch 的次序一致：AppTrade 先收到出栈，AppShare 的出栈清理在后。
        mirror = navigation.$path.sink { path in
            MainActor.assumeIsolated { routing.router.path = path }
        }
        let sharing = AppShare(
            network: fixture.network, router: navigation, lifetimes: WebRouteLifetimes(router: navigation)
        )
        share = sharing
        let paste = Self.makeClipboard(fixture, router: navigation)
        clipboard = paste
        sharing.me = fixture.me
        sharing.clipboard = paste
        let bytes = ProductVisualImages.stripes()
        sharing.fetchImage = { _ in bytes }
        let card = Self.card(platform)
        let key = try XCTUnwrap(card["product_key"] as? String)
        navigation.open(RouteRequest(
            route: "ProductDetail", values: ["platform": .string(platform), "product_key": .string(key)], from: .inApp
        ))
        let product = try XCTUnwrap(navigation.path.last)
        detail = product
        XCTAssertEqual(product.route, "ProductDetail")
        XCTAssertTrue(sharing.open(from: card, origin: product.id), "前提是本平台可以分享")
        let opened = try XCTUnwrap(navigation.path.last)
        XCTAssertEqual(opened.route, AppShare.route)
        origin = opened
        page = sharing.page(opened)
    }

    private static func makeClipboard(_ fixture: MeAppFixture, router: Router) -> AppClipboard {
        let client = fixture.client
        let routing = fixture.routing
        let paste = AppClipboard(
            system: FakeSystemClipboard(), store: MemoryClipboardHashStore(), api: client, router: router,
            deps: AppClipboard.Deps(
                privacy: { routing.privacy.routerPrivacy }, privacyPrompting: { routing.showsPrivacyDialog },
                forceUpdate: { routing.mustShowForceUpdate }, configJson: { fixture.config.snapshotJson },
                guest: { !fixture.login.loggedIn }, sessionGeneration: { client.sessionGeneration },
                networkEpoch: { client.invalidationTicket }
            )
        )
        paste.purchaseSource = fixture.config
        return paste
    }

    func finish() {
        router.path.removeAll()
        manage = nil
        for id in Network.heldIds {
            Network.release(id, with: .disconnect)
        }
    }

    // MARK: - 分享页

    /// 首次生成被授权码拦下。列表、授权地址和绑定都由用例逐个放行。
    func requireAuthorization(config: String) async throws {
        let paths = [Self.shares, Stub.list, Stub.url, Stub.bind, PddReturnStub.url]
        let me = MeSamples.me()
        Network.install { request in
            if paths.contains(request.path) {
                return .hold
            }
            switch request.path {
            case "/v1/me": return Stub.success(me)
            case "/v1/config": return Stub.success(config)
            default: return Stub.success("{}")
            }
        }
        page.controller.start()
        try await rejectShare(1)
    }

    private func rejectShare(_ number: Int) async throws {
        let creation = try await heldShare(number)
        Network.release(creation.id, with: .envelope(code: code, data: "{}", headers: [:]))
        await authResetWait { self.page.controller.phase != .generating }
        XCTAssertTrue(page.controller.acceptsAuthorization(code), "前提是分享页给出去授权")
    }

    private func heldShare(_ number: Int) async throws -> Network.Recorded {
        func target() -> Network.Recorded? {
            Network.requests("POST", Self.shares).dropFirst(number - 1).first
        }
        await authResetWait { target().map { Network.heldIds.contains($0.id) } ?? false }
        let request = try XCTUnwrap(target(), "缺少第 \(number) 次生成请求")
        XCTAssertTrue(Network.heldIds.contains(request.id))
        return request
    }

    /// 退出原分享页，从同一商品再进一次。
    func reopenShare() async throws {
        let previous = origin
        router.close(previous)
        XCTAssertEqual(router.path.last?.id, detail.id)
        XCTAssertTrue(share.open(from: Self.card(platform), origin: detail.id))
        origin = try XCTUnwrap(router.path.last)
        XCTAssertNotEqual(origin.id, previous.id)
        page = share.page(origin)
        page.controller.start()
        try await rejectShare(2)
    }

    /// 用户在分享页点一次【去授权】。
    func click() throws {
        XCTAssertEqual(router.path.last?.id, origin.id)
        page.onAuthorize(code)
        let opened = try XCTUnwrap(router.path.last)
        XCTAssertEqual(opened.route, AppShare.authManageRoute, "分享页仍须能去授权或回查")
        let pending = try XCTUnwrap(share.authorization(for: opened.id))
        let config = trade.authManagePage(opened, webCode: web.authorizer)
        let navigation = router
        config.onBack = { navigation.close(opened) }
        top = opened
        action = pending
        manage = config
        pending.start(config)
    }

    /// 点一次【去授权】，返回这次点击发出的列表查询。
    func clickAndRead() async throws -> Int {
        let sent = Stub.count(Stub.list)
        try click()
        return try await Stub.held(Stub.list, number: sent + 1)
    }

    // MARK: - 返回

    /// 导航栏返回或侧滑。系统直接出栈，不经过进度页的【取消】，页面配置随视图释放。
    func systemBack() throws {
        let opened = try XCTUnwrap(top)
        XCTAssertEqual(router.path.last?.id, opened.id, "前提是授权页还在栈顶")
        router.close(opened)
        cameBack()
    }

    /// 等授权页自己返回。
    func waitReturn() async {
        await authResetWait { self.router.path.last?.id == self.origin.id }
        cameBack()
    }

    /// 与 ProductShareRouteView.onAppear 的次序相同。重复出现不能多做事。
    private func cameBack() {
        XCTAssertEqual(router.path.last?.id, origin.id, "必须回到发起分享的同一页面")
        manage = nil
        page.controller.checkEditorOwner()
        page.onReturn()
        page.onReturn()
    }

    /// 授权页可以自己返回，也可以留在原处等用户返回，两种都接受。
    func returnEitherWay() async throws {
        await authResetDrain()
        if router.path.last?.id == origin.id {
            cameBack()
        } else {
            try systemBack()
        }
    }

    /// 离开 App 再回来。
    func toggleScene() {
        for active in [false, true] {
            sceneChanged(active: active)
        }
    }

    /// 只离开或只回来。离开时进度页先收到场景变化，与 ShareAuthorizationProgress 相同。
    func sceneChanged(active: Bool) {
        if !active, let action, let manage {
            action.cancelBeforeLaunch(manage)
        }
        trade.sceneChanged(active: active)
    }

    // MARK: - 授权进度

    func holdURL() async throws -> Int {
        let list = try await clickAndRead()
        Network.release(list, with: rows("unbound"))
        return try await Stub.held(platform == "pdd" ? PddReturnStub.url : Stub.url, number: 1)
    }

    func openLogin() async throws -> WebCodeFakeLauncher.Start {
        let url = try await holdURL()
        Stub.releaseURL(url, number: 1)
        await authResetWait { self.web.launcher.starts.count == 1 }
        return try XCTUnwrap(web.launcher.starts.first)
    }

    /// 淘宝凭证已提交，绑定请求在途。
    func holdBinding() async throws -> Int {
        let login = try await openLogin()
        login.completion(AuthResetStub.callback, nil)
        let bind = try await Stub.held(Stub.bind, number: 1)
        XCTAssertEqual(manage?.controller.state.confirmingPlatform, platform)
        return bind
    }

    func rows(_ status: String) -> Network.Reply {
        platform == "pdd" ? PddReturnStub.rows(status) : Stub.rows(status)
    }

    // MARK: - 核对

    /// 停在分享页，没有用户点击就不生成，也不自行查询。
    func expectNothingGenerated(creations: Int = 1) async {
        let lists = Stub.count(Stub.list)
        await authResetDrain()
        XCTAssertEqual(router.path.last?.id, origin.id)
        XCTAssertEqual(Stub.count(Self.shares), creations, "没有确认本次授权不能生成")
        XCTAssertNil(page.controller.materials)
        XCTAssertTrue(page.controller.acceptsAuthorization(code), "分享页仍可继续")
        XCTAssertEqual(Stub.count(Stub.list), lists, "没有用户点击不能查询")
    }

    /// 这次点击查到 active。先前的授权动作已经交出凭证或打开平台，应完成并只生成一次。
    func expectGenerated(reading list: Int) async throws {
        XCTAssertEqual(Stub.count(Self.shares), 1, "查询返回之前不能生成")
        Network.release(list, with: rows("active"))
        await waitReturn()
        let created = try await heldShare(2)
        let first = try XCTUnwrap(Network.requests("POST", Self.shares).first)
        let keys = try [first, created].map { try XCTUnwrap($0.header("Idempotency-Key")) }
        XCTAssertNotEqual(keys[0], keys[1], "不能重放已被授权码拒绝的请求")
        Network.release(created.id, with: Stub.success(DebugFakeShare.materials(1)))
        await authResetWait { self.page.controller.phase == .ready }
        XCTAssertEqual(page.controller.phase, .ready)
        XCTAssertNotNil(page.controller.materials)
        page.onReturn()
        await authResetDrain()
        XCTAssertEqual(Stub.count(Self.shares), 2, "首次被拒加一次成功生成")
    }

    /// 本次没有交出凭证，也没有打开平台。之后查到 active 只说明账号本来就已授权。
    func expectActiveIsNoProof(creations: Int = 1) async throws {
        let list = try await clickAndRead()
        Network.release(list, with: rows("active"))
        await waitReturn()
        await expectNothingGenerated(creations: creations)
    }

    func expectTaobaoAttempts(urls: Int = 1, starts: Int = 1, binds: Int = 1) {
        XCTAssertEqual(Stub.count(Stub.url), urls, "不重新取授权地址")
        XCTAssertEqual(web.launcher.starts.count, starts, "不重新登录")
        XCTAssertEqual(Stub.count(Stub.bind), binds, "凭证只提交一次")
    }
}

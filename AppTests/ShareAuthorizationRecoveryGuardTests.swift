import Clipboard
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

/// 通过 AppShare 的授权入口和返回回调验证真实状态转移。测试用路由表只开放 ProductShare，
/// 仍检查手机号、账号、推广资格与购买状态，不写全局启动参数，不拉起真实授权窗口。
@MainActor
final class ShareAuthorizationRecoveryGuardTests: MeTestCase {
    private typealias Stub = AuthConfirmationStub
    private typealias Network = WalletStubProtocol

    private func start() async throws -> ShareRecoveryFlow {
        let fixture = make()
        _ = await loadedTab(fixture)
        XCTAssertTrue(fixture.me.canPromote)
        let flow = try ShareRecoveryFlow(fixture)
        addTeardownBlock { @MainActor in
            flow.finish()
            await settle()
        }
        try await flow.requireAuthorization()
        return flow
    }

    func testLostBindingResponseRequiresExplicitReadAndConfirmedActiveBeforeGenerating() async throws {
        let flow = try await start()
        let binding = try await flow.holdBinding()
        Network.release(binding, with: .disconnect)
        try await flow.expectManualRead()
        try await flow.readActiveAndFinish(number: 2)
    }

    func testRateLimitedVerificationCanReadAgainAfterRetryAfterWithoutAnotherBinding() async throws {
        let flow = try await start()
        let list = try await flow.holdVerification()
        Network.release(list, with: .envelope(code: 42901, data: "{}", headers: ["Retry-After": "1"]))
        try await flow.expectManualRead()
        // 等真实 Retry-After 到期。倒计时本身不能发起请求。
        try await Task.sleep(nanoseconds: 1_100_000_000)
        XCTAssertEqual(Stub.count(Stub.list), 2)
        try await flow.readActiveAndFinish(number: 3)
    }

    func testDisconnectedVerificationRequiresManualReadNotAnotherWebLogin() async throws {
        let flow = try await start()
        let list = try await flow.holdVerification()
        let retry = try await disconnectReadAndRetry(flow, first: list, path: Stub.list)
        try await flow.expectManualRead()
        let firstAction = try XCTUnwrap(flow.pending)
        XCTAssertEqual(Stub.count(Stub.list), 3, "首查、绑定后回查与客户端重试。不点击不能继续查")
        XCTAssertEqual(Stub.count(Stub.url), 1)
        XCTAssertEqual(flow.web.launcher.starts.count, 1)
        try await flow.readActiveAndFinish(number: 4)
        let manual = try XCTUnwrap(flow.pending)
        XCTAssertNotEqual(manual.management, firstAction.management, "新查询必须由分享页的另一次点击发起")
        XCTAssertEqual(manual.origin, firstAction.origin)
        let reads = Network.requests("GET", Stub.list)
        XCTAssertEqual(reads.filter { $0.id != retry }.count, 3, "扣除本轮唯一的自动重试，仍然只有三次列表查询")
        XCTAssertGreaterThan(try XCTUnwrap(reads.last).id, retry)
    }

    func testLossBeforeCredentialSubmissionCannotTreatLaterActiveAsThisBinding() async throws {
        let flow = try await start()
        let url = try await flow.holdURL()
        XCTAssertEqual(Stub.count(Stub.url), 1)
        let retry = try await disconnectReadAndRetry(flow, first: url, path: Stub.url)
        try await flow.expectNoProof()
        let firstAction = try XCTUnwrap(flow.pending)
        XCTAssertEqual(Stub.count(Stub.list), 1, "未再次点击前不能主动查询授权列表")
        XCTAssertEqual(Stub.count(Stub.url), 2)
        let read = try await flow.readAgain(number: 2)
        let manual = try XCTUnwrap(flow.pending)
        XCTAssertNotEqual(manual.management, firstAction.management)
        XCTAssertEqual(manual.origin, firstAction.origin)
        XCTAssertGreaterThan(read, retry)
        Network.release(read, with: Stub.rows("active"))
        try await flow.expectNoProof()
        XCTAssertEqual(Stub.count(Stub.list), 2)
        XCTAssertEqual(Stub.count(Stub.url), 2)
        XCTAssertEqual(Network.requests("GET", Stub.url).filter { $0.id != retry }.count, 1,
                       "取地址只有第一次点击发起的那一次，随后只查列表")
        XCTAssertEqual(Stub.count(Stub.bind), 0)
        XCTAssertTrue(flow.web.launcher.starts.isEmpty)
    }

    /// 故意让同一次逻辑读取的两次传输都断连。下一次明确点击前，不能把自动重试误当成新查询。
    private func disconnectReadAndRetry(_ flow: ShareRecoveryFlow, first: Int, path: String) async throws -> Int {
        let verifying = path == Stub.list
        let number = verifying ? 2 : 1
        let operationID = verifying ? TradeOperations.listUnionBindings : TradeOperations.getUnionAuthUrl
        let operation = try XCTUnwrap(ApiOperations.byId(operationID))
        XCTAssertEqual(operation.method, "GET")
        XCTAssertEqual(RetryPolicy.forOperation(operation).autoRetries, 1)
        let original = try XCTUnwrap(Network.requests("GET", path).first { $0.id == first })
        XCTAssertEqual(Stub.count(path), number)
        let action = try XCTUnwrap(flow.pending)
        let controller = try XCTUnwrap(flow.manage).controller
        let stage: AuthManageStage = verifying ? .refreshingBindings : .requestingAddress
        XCTAssertEqual(controller.state.stage, stage)
        Network.release(first, with: .disconnect)
        let retry = try await Stub.held(path, number: number + 1)
        let second = try XCTUnwrap(Network.requests("GET", path).first { $0.id == retry })
        XCTAssertGreaterThan(retry, first)
        XCTAssertEqual(second.host, original.host)
        XCTAssertEqual(second.query, original.query)
        XCTAssertNotEqual(try XCTUnwrap(second.header(HeaderNames.traceId)),
                          try XCTUnwrap(original.header(HeaderNames.traceId)), "每次实际发送必须重新生成请求追踪号")
        XCTAssertEqual(Stub.count(path), number + 1)
        XCTAssertTrue(flow.pending === action)
        XCTAssertTrue(flow.manage?.controller === controller)
        XCTAssertEqual(flow.router.path.last?.id, action.management)
        XCTAssertEqual(controller.state.stage, stage)
        XCTAssertEqual(controller.state.busyPlatform, "taobao")
        XCTAssertFalse(action.ended)
        XCTAssertEqual(action.confirming, verifying)
        XCTAssertNil(action.confirmed)
        XCTAssertEqual(flow.web.launcher.starts.count, verifying ? 1 : 0)
        XCTAssertEqual(Stub.count(Stub.bind), verifying ? 1 : 0)
        XCTAssertEqual(Stub.count(ShareRecoveryFlow.shares), 1)
        XCTAssertNil(flow.page.controller.materials)
        Network.release(retry, with: .disconnect)
        return retry
    }

    func testAuthorizationURLBlockedReturnsToContactWithoutAnotherAuthorization() async throws {
        let flow = try await start()
        let url = try await flow.holdURL()
        Network.release(url, with: .envelope(code: 30153, data: "{}", headers: [:]))
        try await flow.expectBlocked()
        XCTAssertEqual(Stub.count(Stub.bind), 0)
        XCTAssertTrue(flow.web.launcher.starts.isEmpty)
    }

    func testBindingBlockedReturnsToContactWithoutAnotherAuthorization() async throws {
        let flow = try await start()
        let bind = try await flow.holdBinding()
        Network.release(bind, with: .envelope(code: 30153, data: "{}", headers: [:]))
        try await flow.expectBlocked()
        XCTAssertEqual(Stub.count(Stub.bind), 1)
        XCTAssertEqual(flow.web.launcher.starts.count, 1)
    }
}

/// 边界用例在 ShareAuthorizationEdgeGuardTests 扩展，两个文件共用这一套真实组合。
@MainActor
final class ShareRecoveryFlow {
    typealias Stub = AuthConfirmationStub
    typealias Network = WalletStubProtocol
    static let shares = "/v1/shares"
    let app: MeAppFixture
    let router: Router
    private let clipboard: AppClipboard
    private let trade: AppTrade
    let source: AppShare
    let detail: RouteDestination
    var page: ProductSharePageConfig
    var origin: RouteDestination
    private let confirmations = AuthManageConfirmations()
    private(set) var pending: ShareAuthorizationReturn?
    private(set) var manage: AuthManagePageConfig?
    let web = WebCodeAuthorizerRig()

    static var card: [String: Any] {
        var card = AuthResetRig.card
        card.removeValue(forKey: "link_id")
        return card
    }

    init(_ fixture: MeAppFixture) throws {
        app = fixture
        var routes = AppRouting.routeTable
        routes[AppShare.route] = try XCTUnwrap(routes[AppShare.route]).withSinceIOS("0.0.0")
        let routing = fixture.routing
        let navigation = Router(
            routes: routes, pendingStore: PendingActionStore(backend: MemoryPendingBackend()),
            state: { routing.guardState }
        )
        router = navigation
        trade = AppTrade(
            network: fixture.network, config: fixture.config, privacy: routing.privacy, routing: routing,
            login: fixture.login, credentialsReadable: { fixture.runner.credentialsReadable }, track: { _, _ in }
        )
        let client = fixture.client
        let paste = AppClipboard(
            system: FakeSystemClipboard(), store: MemoryClipboardHashStore(), api: client, router: navigation,
            deps: AppClipboard.Deps(
                privacy: { routing.privacy.routerPrivacy }, privacyPrompting: { routing.showsPrivacyDialog },
                forceUpdate: { routing.mustShowForceUpdate }, configJson: { fixture.config.snapshotJson },
                guest: { !fixture.login.loggedIn }, sessionGeneration: { client.sessionGeneration },
                networkEpoch: { client.invalidationTicket }
            )
        )
        clipboard = paste
        paste.purchaseSource = fixture.config
        let share = AppShare(
            network: fixture.network, router: navigation, lifetimes: WebRouteLifetimes(router: navigation)
        )
        source = share
        share.me = fixture.me
        share.clipboard = paste
        let bytes = ProductVisualImages.stripes()
        share.fetchImage = { _ in bytes }
        navigation.open(RouteRequest(
            route: "ProductDetail", values: ["platform": .string("taobao"), "product_key": .string("tb:milk")],
            from: .inApp
        ))
        let product = try XCTUnwrap(navigation.path.last)
        detail = product
        XCTAssertEqual(product.route, "ProductDetail")
        XCTAssertTrue(share.open(from: Self.card, origin: product.id))
        let opened = try XCTUnwrap(navigation.path.last)
        XCTAssertEqual(opened.route, AppShare.route)
        origin = opened
        page = share.page(opened)
    }

    func finish() {
        manage?.controller.leave()
        router.path.removeAll()
        page.controller.leave()
        for id in Network.heldIds {
            Network.release(id, with: .disconnect)
        }
    }

    func requireAuthorization() async throws {
        let paths = [Self.shares, Stub.list, Stub.url, Stub.bind]
        Network.install { request in
            if paths.contains(request.path) {
                return .hold
            }
            return Stub.success(request.path == "/v1/me" ? MeSamples.me() : "{}")
        }
        page.controller.start()
        let initial = try await heldShare(1)
        let data = #"{"auth_url":"https://oauth.example.invalid/authorize","state":"S0","auth_methods":["web_code"]}"#
        Network.release(initial.id, with: .envelope(code: 30101, data: data, headers: [:]))
        await waitUntil { self.page.controller.phase != .generating }
        XCTAssertTrue(page.controller.acceptsAuthorization(30101))
    }

    func readAgain(number: Int) async throws -> Int {
        try clickAuthorize()
        return try await Stub.held(Stub.list, number: number)
    }

    /// 用户在原分享页明确点一次【去授权】。
    func clickAuthorize() throws {
        XCTAssertEqual(router.path.last?.id, origin.id)
        page.onAuthorize(30101)
        let top = try XCTUnwrap(router.path.last)
        XCTAssertEqual(top.route, AppShare.authManageRoute)
        let action = try XCTUnwrap(source.authorization(for: top.id))
        let owner = trade.requestOwnership()
        let client = app.client
        let navigation = router
        let controller = AuthManageController(
            api: client, executor: trade.executor, ports: trade.ports, webCode: web.authorizer,
            baichuan: AppTradeStartup.shared.baichuan, ownership: owner, confirmations: confirmations,
            resultVisible: { _ in navigation.path.last?.id == top.id },
            stillOwned: { client.sessionGeneration == owner.generation && client.invalidationTicket == owner.epoch }
        )
        let config = AuthManagePageConfig(controller: controller, texts: trade.texts)
        config.onBack = {
            navigation.close(top)
            controller.leave()
        }
        pending = action
        manage = config
        action.start(config)
    }

    func holdURL() async throws -> Int {
        let list = try await readAgain(number: 1)
        Network.release(list, with: Stub.rows("unbound"))
        return try await Stub.held(Stub.url, number: 1)
    }

    func holdBinding() async throws -> Int {
        let url = try await holdURL()
        Stub.releaseURL(url, number: 1)
        await waitUntil { self.web.launcher.starts.count == 1 }
        let start = try XCTUnwrap(web.launcher.starts.first)
        let callback = try XCTUnwrap(URL(string: "couli://auth/taobao?code=C1&state=S1"))
        start.completion(callback, nil)
        let bind = try await Stub.held(Stub.bind, number: 1)
        XCTAssertEqual(pending?.confirming, true)
        XCTAssertEqual(manage?.controller.state.confirmingPlatform, "taobao")
        return bind
    }

    func holdVerification() async throws -> Int {
        let bind = try await holdBinding()
        Network.release(bind, with: Stub.bound)
        let read = try await Stub.held(Stub.list, number: 2)
        XCTAssertEqual(pending?.confirming, true)
        XCTAssertEqual(Stub.count(Self.shares), 1)
        return read
    }

    func expectManualRead() async throws {
        let action = try await returnToShare()
        XCTAssertNil(action.confirmed)
        XCTAssertTrue(action.needsVerification, "只有继续回查才能确认结果，不得重新提交已交出的凭证")
        XCTAssertEqual(Stub.count(Self.shares), 1)
        XCTAssertNil(page.controller.materials)
        XCTAssertEqual(Stub.count(Stub.bind), 1)
    }

    func expectNoProof() async throws {
        let action = try await returnToShare()
        XCTAssertNil(action.confirmed)
        XCTAssertFalse(action.needsVerification)
        XCTAssertEqual(Stub.count(Self.shares), 1)
        XCTAssertNil(page.controller.materials)
    }

    func expectBlocked() async throws {
        let action = try await returnToShare()
        XCTAssertNil(action.confirmed)
        XCTAssertFalse(action.needsVerification)
        let controller = page.controller
        XCTAssertFalse(controller.acceptsAuthorization(30101))
        guard case .failed(.refused(30153, _)) = controller.phase else {
            return XCTFail("停用应切到分享页的联系客服和返回商品状态")
        }
        page.onAuthorize(30101)
        controller.retry()
        await settle()
        XCTAssertEqual(router.path.last?.id, origin.id)
        XCTAssertEqual(Stub.count(Stub.url), 1)
        XCTAssertEqual(Stub.count(Stub.list), 1)
        XCTAssertEqual(Stub.count(Self.shares), 1)
        XCTAssertNil(controller.materials)
    }

    func readActiveAndFinish(number: Int) async throws {
        let retry = try await readAgain(number: number)
        XCTAssertEqual(Stub.count(Stub.url), 1)
        XCTAssertEqual(Stub.count(Stub.bind), 1)
        XCTAssertEqual(Stub.count(Self.shares), 1)
        Network.release(retry, with: Stub.rows("active"))
        let action = try await returnToShare()
        XCTAssertEqual(action.confirmed?.authorized, true)
        XCTAssertFalse(action.needsVerification)
        let created = try await heldShare(2)
        let first = try XCTUnwrap(Network.requests("POST", Self.shares).first)
        let firstKey = try XCTUnwrap(first.header("Idempotency-Key"))
        let secondKey = try XCTUnwrap(created.header("Idempotency-Key"))
        XCTAssertNotEqual(firstKey, secondKey)
        Network.release(created.id, with: Stub.success(DebugFakeShare.materials(1)))
        await waitUntil { self.page.controller.phase == .ready }
        XCTAssertNotNil(page.controller.materials)
        page.onReturn()
        await authResetDrain()
        XCTAssertEqual(Stub.count(Self.shares), 2)
        XCTAssertEqual(Stub.count(Stub.list), number)
        XCTAssertEqual(Stub.count(Stub.url), 1)
        XCTAssertEqual(Stub.count(Stub.bind), 1)
        XCTAssertEqual(web.launcher.starts.count, 1)
        XCTAssertEqual(clipboard.readCount, 0)
    }

    @discardableResult
    func returnToShare() async throws -> ShareAuthorizationReturn {
        let action = try XCTUnwrap(pending)
        await waitUntil("必须回到发起分享的同一页面") { self.router.path.last?.id == self.origin.id }
        XCTAssertTrue(action.ended)
        page.onReturn()
        page.onReturn()
        return action
    }

    func heldShare(_ number: Int) async throws -> Network.Recorded {
        func target() -> Network.Recorded? {
            Network.requests("POST", Self.shares).dropFirst(number - 1).first
        }
        await authResetWait {
            guard let entry = target() else { return false }
            return Network.heldIds.contains(entry.id)
        }
        let request = try XCTUnwrap(target())
        XCTAssertTrue(Network.heldIds.contains(request.id))
        return request
    }
}

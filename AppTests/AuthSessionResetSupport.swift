import AuthenticationServices
@testable import Couli
import CouliNetwork
import Foundation
import ObjectiveC
import Router
import Trade
import XCTest

// FU-IOS-TB-AUTH-LAUNCH-PERMIT P2 的 App 层夹具：本机假服务回答、系统授权会话的截获、AppTrade 的真实接线。

/// 本机假服务（AppStubProtocol）：open 回 30101、auth-url 回授权上下文、bindings 可挂住、列表回未授权。
enum AuthResetStub {
    static let state = "S1"
    static let callback = URL(string: "couli://auth/taobao?code=C1&state=S1")
    private static let authData = "{\"auth_url\":\"https://oauth.taobao.com/authorize?view=wap\","
        + "\"state\":\"S1\",\"auth_methods\":[\"web_code\"]}"

    static func install(holdBindings: Bool = false) {
        AppStubProtocol.install { request in
            Self.reply(request.path, holdBindings: holdBindings)
        }
    }

    private static func reply(_ path: String, holdBindings: Bool) -> AppStubProtocol.Reply {
        if path == "/v1/config" {
            return envelope(#"{"features":{"platform_status":{"taobao":"on"}}}"#)
        }
        if path.hasSuffix("/open") {
            return envelope(authData, code: 30101)
        }
        if path.hasSuffix("/auth-url") {
            return envelope(authData)
        }
        if path.hasSuffix("/taobao/bindings") {
            return holdBindings ? .hold : envelope("{\"platform\":\"taobao\",\"status\":\"active\"}")
        }
        if path.hasSuffix("/unions/bindings") {
            return envelope("{\"items\":[{\"platform\":\"taobao\",\"status\":\"unbound\"}]}")
        }
        return envelope("{}")
    }

    private static func envelope(_ data: String, code: Int = 0) -> AppStubProtocol.Reply {
        .json(
            status: code == 0 ? 200 : 400,
            body: "{\"code\":\(code),\"msg\":\"\",\"data\":\(data),\"trace_id\":\"t\"}"
        )
    }

    /// 发出过的 bindings 次数。
    static var binds: Int {
        AppStubProtocol.requests.filter { $0.path.hasSuffix("/taobao/bindings") }.count
    }
}

/// 截获系统授权会话：替换 `ASWebAuthenticationSession` 的 start / cancel（不弹系统页），记下启动与取消次数。
/// 截获期间强引用每个会话，`uninstall` 先还原实现再放掉。用例一律经 `installed(for:)` 装：收尾先登记、再替换，
/// 所以用例抛错、断言失败、setUp 中途失败都会收尾（AuthSystemSessionProbeTests 自检）。
/// 收尾的次序固定：先收现场（`beforeRestore` 登记的：清栈离页，之后流程的归属已失效，不会再拉起）、等它收敛，再还原——还原之后
/// 不再有会话 start / cancel 落到系统上。
/// 保证不了的：用例永久挂住时走不到收尾。启用了执行时限的，进程被结束重启，替换只在进程内、随之消失（框架行为，没实测；时限到了
/// 是否先跑收尾也没核过）；没启用的，同进程也不会再有后续用例。
final class AuthSystemSessionProbe: @unchecked Sendable {
    /// 两个方法此刻的实现（地址）。
    struct Implementations: Equatable {
        let start: UInt
        let cancel: UInt
    }

    enum ProbeError: Error {
        case methodMissing
        /// 装之前就不是系统实现（别的用例漏了还原）：已先还原，再报错。
        case leftover
    }

    /// 系统实现：本进程第一次用到时、任何替换之前取下（`install` 最先读它）。
    static let original = current()

    private let lock = NSLock()
    private var sessions: [AnyObject] = []
    private var cancelled: [ObjectIdentifier] = []
    private var replaced = false
    @MainActor private var hooks: [@MainActor () -> Void] = []

    static func current() -> Implementations {
        Implementations(
            start: address(#selector(ASWebAuthenticationSession.start)),
            cancel: address(#selector(ASWebAuthenticationSession.cancel))
        )
    }

    private static func address(_ selector: Selector) -> UInt {
        guard let method = class_getInstanceMethod(ASWebAuthenticationSession.self, selector) else { return 0 }
        return UInt(bitPattern: method_getImplementation(method))
    }

    private static func set(_ selector: Selector, _ implementation: IMP?) {
        guard let implementation, let method = class_getInstanceMethod(ASWebAuthenticationSession.self, selector)
        else { return }
        method_setImplementation(method, implementation)
    }

    private static func restore() {
        set(#selector(ASWebAuthenticationSession.start), IMP(bitPattern: original.start))
        set(#selector(ASWebAuthenticationSession.cancel), IMP(bitPattern: original.cancel))
    }

    /// 先登记收尾（收现场 → 还原），再替换。
    @MainActor
    static func installed(for testCase: XCTestCase) throws -> AuthSystemSessionProbe {
        let probe = AuthSystemSessionProbe()
        testCase.addTeardownBlock { @MainActor in
            await probe.settleAndUninstall()
        }
        try probe.install()
        return probe
    }

    /// 还原之前要收的现场（建现场的函数在点【去授权】之前登记）。
    @MainActor
    func beforeRestore(_ hook: @escaping @MainActor () -> Void) {
        hooks.append(hook)
    }

    /// 收现场、等收敛（离页的取消要再过主线程任务），再还原。
    @MainActor
    func settleAndUninstall() async {
        for hook in hooks {
            hook()
        }
        hooks = []
        await authResetDrain()
        uninstall()
    }

    /// `afterFirst`：换完第一个方法之后调（自检用例在这里抛错，模拟中途失败）。
    func install(afterFirst: () throws -> Void = {}) throws {
        let original = Self.original
        guard original.start != 0, original.cancel != 0 else { throw ProbeError.methodMissing }
        guard Self.current() == original else {
            Self.restore()
            throw ProbeError.leftover
        }
        let onStart: @convention(block) (AnyObject) -> Bool = { [weak self] session in
            self?.noteStart(session)
            return true
        }
        let onCancel: @convention(block) (AnyObject) -> Void = { [weak self] session in
            self?.noteCancel(session)
        }
        lock.withLock { replaced = true }
        Self.set(#selector(ASWebAuthenticationSession.start), imp_implementationWithBlock(onStart))
        try afterFirst()
        Self.set(#selector(ASWebAuthenticationSession.cancel), imp_implementationWithBlock(onCancel))
    }

    /// 还原（可重复调；没装过的什么都不做，不碰别的截获）。
    func uninstall() {
        let mine = lock.withLock {
            defer { replaced = false }
            return replaced
        }
        guard mine else { return }
        Self.restore()
        lock.withLock { sessions = [] }
    }

    var starts: Int {
        lock.withLock { sessions.count }
    }

    /// 第 `index` 个启动的会话被取消了几次。
    func cancels(_ index: Int = 0) -> Int {
        lock.withLock {
            guard index < sessions.count else { return 0 }
            let id = ObjectIdentifier(sessions[index])
            return cancelled.filter { $0 == id }.count
        }
    }

    private func noteStart(_ session: AnyObject) {
        lock.withLock { sessions.append(session) }
    }

    private func noteCancel(_ session: AnyObject) {
        lock.withLock { cancelled.append(ObjectIdentifier(session)) }
    }
}

/// 主线程上的小记录（排进主线程任务的闭包里写、用例里读）。
@MainActor
final class AuthResetTrace {
    var entries: [String] = []
}

/// 等条件成立（最多约 4 秒；不成立就返回，由随后的断言判红）。只用于新旧行为都成立的前提。
@MainActor
func authResetWait(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<400 {
        if condition() {
            return
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}

/// 固定时长的收敛等待（约 0.4 秒）：不看任何条件，红断言放在它之后。
@MainActor
func authResetDrain() async {
    for _ in 0..<40 {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}

/// AppNetwork + AppRouting + AppLogin + AppTrade 的真实组合（已登录 user-a）。
@MainActor
struct AuthResetRig {
    let fixture: OrdersAppFixture
    let trade: AppTrade

    static func make(suiteName: String, defaults: UserDefaults) -> AuthResetRig {
        let fixture = OrdersAppFixture.make(suiteName: suiteName, defaults: defaults)
        let runner = fixture.runner
        let trade = AppTrade(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            login: fixture.login, credentialsReadable: { runner.credentialsReadable }, track: { _, _ in }
        )
        return AuthResetRig(fixture: fixture, trade: trade)
    }

    var router: Router {
        fixture.routing.router
    }

    static let card: TradeObject = [
        "product_key": "tb:milk", "item_ref": "ref-tb:milk", "platform": "taobao", "title": "milk title",
        "price_fen": 5678, "coupon_fen": 1000, "final_price_fen": 4678, "est_net_price_fen": 4555,
        "rebate_min_fen": 123, "rebate_max_fen": 234, "rebate_basis": "normal", "benefit_tags": ["x"],
        "link_id": "L1", "cta": ["text_key": "btn.buy.coupon"], "availability": "ok",
        "disclaimer_keys": ["price_basis", "rebate_estimate"],
    ]

    func openManageRoute() throws -> RouteDestination {
        router.open(RouteRequest(route: "AuthManage", from: .inApp))
        let destination = try XCTUnwrap(router.path.last)
        XCTAssertEqual(destination.route, "AuthManage", "前提：授权管理页已打开")
        return destination
    }

    func openProductRoute() throws -> RouteDestination {
        router.open(RouteRequest(
            route: "ProductDetail", values: ["platform": .string("taobao"), "product_key": .string("tb:milk")],
            from: .inApp
        ))
        let destination = try XCTUnwrap(router.path.last)
        XCTAssertEqual(destination.route, "ProductDetail", "前提：商品页已打开")
        return destination
    }

    /// 授权管理页：经 AppTrade 的真实接线。
    func managePage(_ destination: RouteDestination) -> AuthManageController {
        trade.authManagePage(destination).controller
    }

    /// 购买页：经 AppTrade 的真实接线。
    func purchasePage(_ destination: RouteDestination) -> OpenPurchaseController {
        trade.makePurchase(for: destination, updateCard: { _, _ in }, refetchCard: { _, _, _ in })
    }

    /// 授权管理页换上给定授权器（归属比较与 AppTrade.authManagePage 同写法；不登记进 AppTrade）。
    func manage(webCode: any WebCodeAuthorizer) -> AuthManageController {
        let client = fixture.network.client
        let ownership = trade.requestOwnership()
        return AuthManageController(
            api: client, executor: trade.executor, ports: trade.ports, webCode: webCode,
            baichuan: AppTradeStartup.shared.baichuan, ownership: ownership,
            stillOwned: {
                client.sessionGeneration == ownership.generation && client.invalidationTicket == ownership.epoch
            }
        )
    }

    /// 购买页换上给定授权器（来源与归属比较同 AppTrade.makePurchase；不登记进 AppTrade）。
    func purchase(webCode: any WebCodeAuthorizer) -> OpenPurchaseController {
        let trade = trade
        let controller = OpenPurchaseController(
            api: fixture.network.client, executor: trade.executor, ports: trade.ports,
            env: AppPurchaseEnv(trade: trade, updateCard: { _, _ in }, refetchCard: { _, _, _ in }),
            pending: trade.pending, counter: trade.counter, tips: trade.tips, webCode: webCode,
            baichuan: AppTradeStartup.shared.baichuan
        )
        controller.jumpOrigin = { trade.ownershipKey(trade.requestOwnership()) }
        controller.jumpSource = {
            let request = trade.requestOwnership()
            return JumpSource(origin: trade.ownershipKey(request), request: request)
        }
        controller.requestCurrent = AppTrade.requestCurrent(fixture.network.client)
        return controller
    }

    /// 授权管理页：加载 → 点【去授权】。
    func tap(_ manage: AuthManageController) async {
        manage.load()
        await authResetWait { manage.state.phase == .content }
        XCTAssertEqual(manage.state.phase, .content, "前提：列表已加载")
        manage.authorize("taobao")
    }

    /// 购买页：点购买 → AuthSheet → 点【去授权】。
    func tap(_ purchase: OpenPurchaseController) async {
        // 走实际的远程配置加载，不能用冷启动的缺省值证明平台可以购买。
        fixture.config.startIfSettled(.settled)
        await authResetWait { fixture.config.store.allowsTransactions }
        XCTAssertEqual(trade.platformStatus("taobao"), "on", "前提：已收到可交易的平台配置")
        purchase.buy(Self.card, spm: nil)
        await authResetWait { purchase.state.dialog == .authSheet(platform: "taobao", busy: false) }
        XCTAssertEqual(
            purchase.state.dialog, .authSheet(platform: "taobao", busy: false), "前提：AuthSheet 已弹出"
        )
        purchase.authorize(purchase.state.dialogTicket)
    }
}

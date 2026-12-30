@testable import Couli
import CouliNetwork
import Foundation
import Product
import ProductSearch
import Router
import Trade
import XCTest

/// 本机假服务的可变脚本：配置开关与进店、反馈的回答。其余接口一律回空对象。
final class DetailRouteScript: @unchecked Sendable {
    enum Answer: Sendable {
        case hold
        case reply(code: Int, data: String)
    }

    private let lock = NSLock()
    private var config = "{}"
    private var shop = Answer.hold
    private var feedback = Answer.hold

    func setConfig(_ json: String) {
        lock.withLock { config = json }
    }

    func setShop(_ answer: Answer) {
        lock.withLock { shop = answer }
    }

    func setFeedback(_ answer: Answer) {
        lock.withLock { feedback = answer }
    }

    func answer(_ path: String) -> AppStubProtocol.Reply {
        let answer: Answer = lock.withLock {
            if path.hasSuffix("/v1/config") {
                return .reply(code: 0, data: config)
            }
            if path.hasSuffix("/shop/open") {
                return shop
            }
            // 购买只看有没有发出，挂住即可，绝不给它可执行的跳转。
            if path.hasSuffix("/open") {
                return .hold
            }
            return path.hasSuffix("/feedback") ? feedback : .reply(code: 0, data: "{}")
        }
        guard case let .reply(code, data) = answer else { return .hold }
        return .json(
            status: code == 0 ? 200 : 400,
            body: "{\"code\":\(code),\"msg\":\"\",\"data\":\(data),\"trace_id\":\"trace-detail\"}"
        )
    }
}

/// 凭据可读性的开关（叠加在真实撤回清理的判定上）。
@MainActor
final class DetailRouteGate {
    var readable = true
}

/// 真实组合：AppNetwork + AppConfig + PrivacyController + AppRouting + AppLogin + AppTrade + AppSearch。
@MainActor
final class DetailRouteScene {
    let rig: AuthResetRig
    let search: AppSearch
    let script: DetailRouteScript
    let gate: DetailRouteGate
    /// 统一客服出口收到的来源路由。
    var contacts: [String] = []

    init(rig: AuthResetRig, script: DetailRouteScript, defaults: UserDefaults) {
        let gate = DetailRouteGate()
        let runner = rig.fixture.runner
        self.rig = rig
        self.script = script
        self.gate = gate
        search = AppSearch(
            network: rig.fixture.network, config: rig.fixture.config, privacy: rig.fixture.privacy,
            routing: rig.fixture.routing, trade: rig.trade, restorationDefaults: defaults,
            credentialsReadable: { gate.readable && runner.credentialsReadable }
        )
    }

    var router: Router {
        rig.router
    }

    var trade: AppTrade {
        rig.trade
    }

    /// 进店请求。
    var shopRequests: [AppStubProtocol.Recorded] {
        AppStubProtocol.requests.filter { $0.path.hasSuffix("/shop/open") }
    }

    /// 购买请求（openLink）。
    var buyRequests: [AppStubProtocol.Recorded] {
        AppStubProtocol.requests.filter { $0.path.hasSuffix("/open") && !$0.path.hasSuffix("/shop/open") }
    }

    var feedbackRequests: [AppStubProtocol.Recorded] {
        AppStubProtocol.requests.filter { $0.path.hasSuffix("/feedback") }
    }

    /// 可反馈、可进店的商品卡。
    static func card(_ platform: String = "taobao") -> TradeObject {
        var card = AuthResetRig.card
        if platform != "taobao" {
            card["platform"] = platform
            card["product_key"] = platform + ":milk"
            card["item_ref"] = "ref-" + platform
        }
        card["quoted_at"] = "2026-12-28T09:30:00+08:00"
        card["shop_entry"] = true
        card["shop_name"] = "sample shop"
        return card
    }

    func routeToDetail(_ platform: String = "taobao") throws -> RouteDestination {
        let key = try XCTUnwrap(Self.card(platform)["product_key"] as? String)
        router.open(RouteRequest(
            route: "ProductDetail", values: ["platform": .string(platform), "product_key": .string(key)],
            from: .inApp
        ))
        let destination = try XCTUnwrap(router.path.last)
        XCTAssertEqual(destination.route, "ProductDetail", "前提：商品详情已打开")
        return destination
    }

    /// 经真实路由与 `AppSearch.productPage` 打开详情，用进程内商品卡进入内容态。
    func openDetail(_ platform: String = "taobao") throws -> (RouteDestination, ProductPageConfig) {
        let destination = try routeToDetail(platform)
        let page = search.productPage(destination)
        page.controller.startSeeded(Self.card(platform))
        XCTAssertEqual(page.controller.snapshot.phase, .content, "前提：商品已显示")
        return (destination, page)
    }

    /// 用搜索页盖住当前页面，返回栈顶的搜索页。
    func cover() throws -> RouteDestination {
        router.open(RouteRequest(route: "Search", from: .inApp))
        let top = try XCTUnwrap(router.path.last)
        XCTAssertEqual(top.route, "Search", "前提：已被搜索页盖住")
        return top
    }

    /// 服务端下发一份新配置（包内配置只换 features.flags），等它真正被本机确认。
    func deliver(
        _ flags: [String: Any], file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let config = rig.fixture.config
        let parsed = try JSONSerialization.jsonObject(with: Data(config.snapshotJson.utf8))
        var root = try XCTUnwrap(parsed as? [String: Any], file: file, line: line)
        var features = root["features"] as? [String: Any] ?? [:]
        features["flags"] = flags
        root["features"] = features
        let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        script.setConfig(String(bytes: data, encoding: .utf8) ?? "{}")
        let before = config.issuedFetchId
        // 第一次是冷启动拉取，之后都是「此刻之后才发出」的拉取。
        config.startIfSettled(.settled)
        if config.issuedFetchId == before {
            config.requestFresh()
        }
        await authResetWait { config.appliedFetchId > before }
        XCTAssertGreaterThan(config.appliedFetchId, before, "前提：新配置已生效", file: file, line: line)
    }

    func signOut() {
        rig.fixture.network.client.signOut()
        rig.fixture.login.host.sessionSynced()
        XCTAssertNil(rig.fixture.network.ownershipNow().account, "前提：已是访客")
    }

    func switchToUserB() throws {
        rig.fixture.network.client.signOut()
        try rig.fixture.tokens.save(access: "at-b", refresh: "rt-b", scope: "full", account: "user-b")
        rig.fixture.login.host.sessionSynced()
        XCTAssertEqual(rig.fixture.network.ownershipNow().account, "user-b", "前提：已换成另一账号")
    }
}

/// 商品详情真实接线用例的共用现场。
@MainActor
class ProductDetailRouteCase: XCTestCase {
    private(set) var suiteName = ""
    private(set) var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        guard !ProcessInfo.processInfo.arguments.contains(DebugFakeLoginServer.launchArgument) else {
            throw XCTSkip("本进程开着假服务：外跳与授权走假端口，这组不适用")
        }
        suiteName = "ProductDetailRouteCase.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        AppStubProtocol.reset()
    }

    /// `contact`：统一客服出口在页面创建之前接上（与 CouliApp 的组装次序一致）。
    func makeScene(contact: Bool = true) -> DetailRouteScene {
        let script = DetailRouteScript()
        AppStubProtocol.install { script.answer($0.path) }
        let scene = DetailRouteScene(
            rig: AuthResetRig.make(suiteName: suiteName, defaults: defaults), script: script, defaults: defaults
        )
        if contact {
            scene.trade.customerService = { [weak scene] in scene?.contacts.append($0) }
        }
        let (suite, stored) = (suiteName, defaults)
        addTeardownBlock { @MainActor in
            scene.router.path.removeAll()
            scene.trade.pending.clear()
            try? scene.rig.fixture.config.store.clearForEnvironmentSwitch()
            await authResetDrain()
            AppStubProtocol.reset()
            stored?.removePersistentDomain(forName: suite)
            try? FileManager.default
                .removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
        }
        return scene
    }

    /// 没有任何自动的购买或分享：不发 openLink、不建购买尝试、不登记待办、不开分享页。
    func assertNoPurchaseOrShare(
        _ scene: DetailRouteScene, _ page: ProductPageConfig, _ why: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(scene.buyRequests.map(\.path), [], "\(why)：不发购买请求", file: file, line: line)
        XCTAssertNil(page.purchase?.current, "\(why)：不建购买尝试", file: file, line: line)
        XCTAssertEqual(page.purchase?.state.phase, .idle, "\(why)：购买状态不动", file: file, line: line)
        XCTAssertNil(page.purchase?.state.dialog, "\(why)：不弹购买弹窗", file: file, line: line)
        XCTAssertNil(scene.trade.pending.peek(), "\(why)：不登记购买待办", file: file, line: line)
        XCTAssertFalse(
            scene.router.path.contains { $0.route == AppShare.route || $0.route == AppShare.hub },
            "\(why)：不开分享页", file: file, line: line
        )
    }
}

import Config
@testable import Couli
import CouliNetwork
import Foundation
import Generated
import OrderCore
import Router
import Trade
import Wallet
import WalletCore
import XCTest

/// `/v1/config.help_links` 的生效范围：订单、提现、购买三处入口只认当前整份配置。
/// 04 §10.1：键未配置时入口不显示，整块缺省等于空表；03 §4.3：只有拉取失败才继续用上次成功的整份配置。
/// 配置只走生产路径：假服务回 `GET /v1/config`，真实 AppConfig 确认后由真实页面接线读取。
@MainActor
final class HelpLinkScopeTests: MeTestCase {
    /// 一个入口的真实读取路径。`read` 给出此刻点入口会打开的目标，没有入口为 nil。
    private struct Entry {
        let key: String
        let config: AppConfig
        let read: () -> RouteTarget?
    }

    private typealias Build = @MainActor () throws -> Entry

    override func setUp() async throws {
        try await super.setUp()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - 三处入口

    private func ordersFixture() -> OrdersAppFixture {
        OrdersAppFixture.make(
            suiteName: suiteName, defaults: defaults, configuration: WalletStubProtocol.configuration()
        )
    }

    /// 订单详情「查看说明」：页面打开后一直拿着同一份 `helpLinks` 回调。
    private func order() throws -> Entry {
        let fixture = ordersFixture()
        let router = fixture.routing.router
        router.open(RouteRequest(route: "OrderDetail", values: ["order_id": .string("o1")], from: .inApp))
        let destination = try XCTUnwrap(router.path.last)
        XCTAssertEqual(destination.route, "OrderDetail", "前提：订单详情已打开")
        let page = fixture.orders.detailPage(destination)
        return Entry(key: PriceCompareEntry.helpLinkKey, config: fixture.config) {
            withExtendedLifetime(fixture) {
                PriceCompareEntry.target(page.helpLinks(), routes: Routes.all)
            }
        }
    }

    /// 提现页「提现规则」：与 WithdrawController.start 同一个读取与校验。
    private func wallet() -> Entry {
        let fixture = WalletAppFixture.make(suiteName: suiteName, defaults: defaults)
        return Entry(key: HelpLink.withdrawRules, config: fixture.wallet.config) {
            HelpLink.target(fixture.wallet.helpLinks(), key: HelpLink.withdrawRules)
                .map { RouteTarget(route: $0.route, params: $0.params) }
        }
    }

    /// 购买弹窗「查看说明」：执行器用的购买环境，取到什么就打开什么。
    private func trade() -> Entry {
        let fixture = ordersFixture()
        let runner = fixture.runner
        let trade = AppTrade(
            network: fixture.network, config: fixture.config, privacy: fixture.privacy, routing: fixture.routing,
            login: fixture.login, credentialsReadable: { runner.credentialsReadable }, track: { _, _ in }
        )
        let env = AppPurchaseEnv(trade: trade, updateCard: { _, _ in }, refetchCard: { _, _, _ in })
        return Entry(key: PurchaseRoutes.helpPriceCompare, config: fixture.config) {
            withExtendedLifetime((fixture, trade)) {
                env.helpLink(PurchaseRoutes.helpPriceCompare)
                    .map { RouteTarget(route: $0.route, params: $0.params) }
            }
        }
    }

    // MARK: - 配置

    private static func link(_ article: String) -> [String: Any] {
        ["route": "Help", "params": ["article_id": article]]
    }

    private static func help(_ article: String) -> RouteTarget {
        RouteTarget(route: "Help", params: ["article_id": article])
    }

    /// 假服务此后回这份配置。`links` 为 nil 时整块不带 `help_links`。
    private func serve(_ links: [String: Any]?) throws {
        let parsed = try JSONSerialization.jsonObject(with: Data(MeSamples.config.utf8))
        var object = try XCTUnwrap(parsed as? [String: Any])
        object["help_links"] = links
        script.ok("GET /v1/config", MeSamples.json(object))
    }

    /// 第一次是冷启动拉取，之后都是此刻之后才发出的拉取。等到服务端的 200 真正生效。
    private func deliver(_ links: [String: Any]?, to config: AppConfig) async throws {
        try serve(links)
        let issued = config.store.issuedFetchId
        config.startIfSettled(.settled)
        if config.store.issuedFetchId == issued {
            config.requestFresh()
        }
        await waitUntil("新的 200 没有生效") { config.store.appliedFetchId > issued }
        XCTAssertEqual(config.source, "current", "前提：生效的是这份 200")
    }

    /// 每个用例自己删掉写进 Application Support 的上次成功配置。
    private func open(_ build: Build) throws -> Entry {
        let entry = try build()
        let config = entry.config
        addTeardownBlock { @MainActor in try? config.cleaner.cleanForEnvironmentSwitch() }
        return entry
    }

    // MARK: - 撤下之后不可再取

    /// 首次有效，之后的 200 整块不带。
    private func checkOmittedBlock(_ build: Build, line: UInt = #line) async throws {
        let entry = try open(build)
        try await deliver([entry.key: Self.link("article-withdrawn")], to: entry.config)
        XCTAssertEqual(entry.read(), Self.help("article-withdrawn"), "前提：第一份 200 有文章", line: line)
        try await deliver(nil, to: entry.config)
        XCTAssertFalse(entry.config.snapshotJson.contains("help_links"), "前提：当前配置整块没有这个键", line: line)
        XCTAssertNil(entry.read(), "整块撤掉后不能回到上一份或包内示例", line: line)
    }

    func testOrderDropsTheArticleWhenTheBlockIsOmitted() async throws {
        try await checkOmittedBlock(order)
    }

    func testWithdrawDropsTheArticleWhenTheBlockIsOmitted() async throws {
        try await checkOmittedBlock(wallet)
    }

    func testPurchaseDropsTheArticleWhenTheBlockIsOmitted() async throws {
        try await checkOmittedBlock(trade)
    }

    /// 首次有效，之后只删这一篇（别的文章还在），再清成空表；重新配置后恢复。
    private func checkRemovedArticle(_ build: Build, line: UInt = #line) async throws {
        let entry = try open(build)
        try await deliver([entry.key: Self.link("article-1")], to: entry.config)
        XCTAssertEqual(entry.read(), Self.help("article-1"), "前提：第一份 200 有文章", line: line)
        try await deliver(["login_help": Self.link("article-login")], to: entry.config)
        XCTAssertNil(entry.read(), "只删这一篇", line: line)
        try await deliver([:], to: entry.config)
        XCTAssertNil(entry.read(), "清成空表", line: line)
        try await deliver([entry.key: Self.link("article-2")], to: entry.config)
        XCTAssertEqual(entry.read(), Self.help("article-2"), "重新配置后用新文章", line: line)
    }

    func testOrderDropsOnlyTheRemovedArticle() async throws {
        try await checkRemovedArticle(order)
    }

    func testWithdrawDropsOnlyTheRemovedArticle() async throws {
        try await checkRemovedArticle(wallet)
    }

    func testPurchaseDropsOnlyTheRemovedArticle() async throws {
        try await checkRemovedArticle(trade)
    }

    /// 包内默认配置带一篇示例比价说明。服务端第一份 200 就没有配置时，不能露出这篇示例。
    private func checkBundledExample(_ build: Build, line: UInt = #line) async throws {
        XCTAssertTrue(DefaultConfig.json.contains("\"price_compare\""), "前提：包内有示例文章", line: line)
        let entry = try open(build)
        XCTAssertEqual(entry.key, "price_compare", "前提：示例就是这个入口的键", line: line)
        try await deliver(nil, to: entry.config)
        XCTAssertNil(entry.read(), "第一份 200 没有配置", line: line)
    }

    func testOrderNeverShowsTheBundledExampleAfterAConfirmedResponse() async throws {
        try await checkBundledExample(order)
    }

    func testPurchaseNeverShowsTheBundledExampleAfterAConfirmedResponse() async throws {
        try await checkBundledExample(trade)
    }

    // MARK: - 拉取失败不是撤下

    /// 失败后继续用当前整份；重启仍失败时用上次成功的整份；重启后服务端确认已撤下，上次那份也不能再用。
    private func checkFailureThenRestart(_ build: Build, line: UInt = #line) async throws {
        let entry = try open(build)
        try await deliver([entry.key: Self.link("article-kept")], to: entry.config)
        let confirmed = entry.config.store.appliedFetchId
        let sent = requests("GET", "/v1/config").count
        script.on("GET /v1/config", .disconnect)
        entry.config.requestFresh()
        await waitUntil("没有重新拉取") { self.requests("GET", "/v1/config").count > sent }
        await settle()
        XCTAssertEqual(entry.config.store.appliedFetchId, confirmed, "前提：这次拉取失败", line: line)
        XCTAssertEqual(entry.read(), Self.help("article-kept"), "拉取失败", line: line)

        // 同一套本机文件重新启动，服务端仍连不上。
        let restarted = try open(build)
        restarted.config.startIfSettled(.settled)
        XCTAssertEqual(restarted.config.source, "lkg", "前提：重启后读到上次成功的配置", line: line)
        XCTAssertEqual(restarted.read(), Self.help("article-kept"), "重启且拉取失败", line: line)

        try await deliver(nil, to: restarted.config)
        XCTAssertNil(restarted.read(), "重启后的 200 已撤下", line: line)
    }

    func testOrderKeepsTheLastConfirmedArticleOnlyWhileFetchingFails() async throws {
        try await checkFailureThenRestart(order)
    }

    func testWithdrawKeepsTheLastConfirmedArticleOnlyWhileFetchingFails() async throws {
        try await checkFailureThenRestart(wallet)
    }

    func testPurchaseKeepsTheLastConfirmedArticleOnlyWhileFetchingFails() async throws {
        try await checkFailureThenRestart(trade)
    }

    // MARK: - 目标只能是帮助文章

    /// HelpLinkTarget：route 只能是 Help，params 只能有一个非空字符串 article_id。
    private func checkInvalidTargets(_ build: Build, line: UInt = #line) async throws {
        let entry = try open(build)
        let invalid: [(name: String, link: [String: Any])] = [
            ("别的路由", ["route": "Wallet", "params": ["article_id": "article-1"]]),
            ("外部网页", ["route": "ExternalPage", "params": ["url": "https://example.test/help"]]),
            ("没有参数", ["route": "Help"]),
            ("没有文章", ["route": "Help", "params": [String: Any]()]),
            ("文章为空", ["route": "Help", "params": ["article_id": ""]]),
            ("文章不是字符串", ["route": "Help", "params": ["article_id": 7]]),
            ("多带参数", ["route": "Help", "params": ["article_id": "article-1", "url": "https://example.test"]]),
        ]
        for item in invalid {
            try await deliver([entry.key: item.link], to: entry.config)
            XCTAssertNil(entry.read(), item.name, line: line)
        }
        try await deliver([entry.key: Self.link("article-1")], to: entry.config)
        XCTAssertEqual(entry.read(), Self.help("article-1"), "对照：合法目标", line: line)
    }

    func testOrderAcceptsOnlyHelpArticles() async throws {
        try await checkInvalidTargets(order)
    }

    func testWithdrawAcceptsOnlyHelpArticles() async throws {
        try await checkInvalidTargets(wallet)
    }

    func testPurchaseAcceptsOnlyHelpArticles() async throws {
        try await checkInvalidTargets(trade)
    }

    // MARK: - 订单的普通帮助

    /// 普通帮助只开帮助中心首页，不借用比价说明的文章。
    func testOrderGeneralHelpStaysParameterless() async throws {
        let fixture = ordersFixture()
        let config = fixture.config
        addTeardownBlock { @MainActor in try? config.cleaner.cleanForEnvironmentSwitch() }
        try await deliver([PriceCompareEntry.helpLinkKey: Self.link("article-price")], to: config)
        let router = fixture.routing.router
        router.open(RouteRequest(route: "OrderDetail", values: ["order_id": .string("o1")], from: .inApp))
        let detail = try XCTUnwrap(router.path.last)
        let page = fixture.orders.detailPage(detail)

        XCTAssertFalse(page.onContactService(), "前提：没接统一客服出口，由页面打开帮助")
        page.onOpen(RouteTarget(route: "Help", params: [:]))

        XCTAssertEqual(router.path.map(\.route), ["OrderDetail", "Help"])
        XCTAssertEqual(router.path.first, detail)
        XCTAssertEqual(router.path.last?.params, [:])
    }
}

/// 提现页整条路径：配置 → 进入页面 → 点【提现规则】。
@MainActor
final class WithdrawHelpLinkScopeTests: WalletFlowTestCase {
    private func deliver(_ links: [String: Any]?, to config: AppConfig) async throws {
        let parsed = try JSONSerialization.jsonObject(with: Data(MeSamples.config.utf8))
        var object = try XCTUnwrap(parsed as? [String: Any])
        object["help_links"] = links
        script.ok("GET /v1/config", MeSamples.json(object))
        let issued = config.store.issuedFetchId
        config.startIfSettled(.settled)
        if config.store.issuedFetchId == issued {
            config.requestFresh()
        }
        await waitUntil("新的 200 没有生效") { config.store.appliedFetchId > issued }
    }

    func testReenteredWithdrawPageHasNoRulesEntryAfterWithdrawal() async throws {
        let fixture = make()
        let config = fixture.wallet.config
        addTeardownBlock { @MainActor in try? config.cleaner.cleanForEnvironmentSwitch() }
        let link: [String: Any] = ["route": "Help", "params": ["article_id": "article-rules"]]
        try await deliver([HelpLink.withdrawRules: link], to: config)
        let first = try await withdraw(fixture)
        actions(first).rules()
        XCTAssertEqual(fixture.router.path.map(\.route), [WalletRoutes.withdraw, WalletRoutes.help], "前提：能打开规则")
        XCTAssertEqual(fixture.router.path.last?.params, ["article_id": .string("article-rules")])

        fixture.router.path = []
        try await deliver(nil, to: config)
        let second = try await withdraw(fixture)
        XCTAssertFalse(first === second, "前提：重新进入是新的页面")
        XCTAssertNil(second.state.helpTarget, "整块撤掉后重新进入，不再有【提现规则】")
        actions(second).rules()
        XCTAssertEqual(fixture.router.path.map(\.route), [WalletRoutes.withdraw], "没有目标时点按不导航")
        XCTAssertTrue(posts.isEmpty, "看规则不能提交提现")
    }
}

import AgentCore
import Clipboard
import Config
@testable import Couli
import CouliNetwork
import Foundation
import ObjectiveC
import Router
@testable import Search
import SwiftUI
import XCTest

/// UI-r4 搜索入口验收的公共部分。真实 SearchRouteView、Router、AppMe、AppConfig、AI 会话，只换传输层。
@MainActor
class SearchEntryTestCase: MeTestCase {
    static let searchPath = "/v1/products/search"
    static let emptyPage = #"{"items":[],"fallback_items":[],"has_more":false,"next_cursor":null}"#

    /// 三个平台都明确给值，不靠包内配置回落。
    static func config(
        search: Set<String> = ["taobao", "jd"], rank: [String] = ["taobao", "jd"], agent: Bool = true
    ) throws -> String {
        let data = Data(MeSamples.config.utf8)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var features = try XCTUnwrap(object["features"] as? [String: Any])
        var flags = features["flags"] as? [String: Any] ?? [:]
        flags["agent.entry.visible"] = agent
        features["flags"] = flags
        features["rank_platforms"] = rank
        features["search_status"] = Dictionary(uniqueKeysWithValues: ["taobao", "jd", "pdd"].map {
            ($0, search.contains($0) ? "on" : "off")
        })
        object["features"] = features
        var assistant = object["agent"] as? [String: Any] ?? [:]
        assistant["enabled"] = agent
        object["agent"] = assistant
        return MeSamples.json(object)
    }

    /// 打开真实搜索路由并挂上页面。`rankReleased` 走 Debug 的路由可用性覆盖，契约里热销榜的 since.ios 还是 null。
    func openScene(
        config: String? = nil, rankReleased: Bool = true, scope: String = "full", query: String? = nil
    ) async throws -> SearchEntryScene {
        try A11yTree.enable(self)
        script.ok("GET /v1/config", try config ?? Self.config())
        script.ok("GET \(Self.searchPath)", Self.emptyPage)
        let app = try rankReleased ? RankRouteRelease.during { make() } : make()
        app.login.agentConfig = app.config
        app.config.startIfSettled(.settled)
        await waitUntil("配置没有确认") { app.config.store.appliedFetchId > 0 }
        if scope != "full" {
            // 配置启动可能触发存量受限令牌复查。在配置稳定后再建立本用例需要的会话。
            try app.tokens.save(access: "at-user-a", refresh: "rt-user-a", scope: scope, account: "user-a")
            app.routing.sessionStateChanged(resumePending: false)
            XCTAssertEqual(app.client.isolatedSessionScope, scope)
        }
        let scene = try SearchEntryScene(app: app, defaults: defaults, query: query)
        addTeardownBlock { @MainActor in scene.canvas.close() }
        await scene.canvas.pump()
        return scene
    }

    /// 服务端下发新配置并等它生效。
    func apply(_ config: String, to scene: SearchEntryScene) async {
        script.ok("GET /v1/config", config)
        let issued = scene.app.config.store.issuedFetchId
        scene.app.config.requestFresh()
        await waitUntil("新配置没有生效") { scene.app.config.store.appliedFetchId > issued }
        await scene.canvas.pump()
    }

    var searches: [WalletStubProtocol.Recorded] {
        requests("GET", Self.searchPath)
    }

    /// 发消息、建会话、读会话都算。点入口不应产生其中任何一个。
    var agentRequests: [String] {
        WalletStubProtocol.requests.filter { $0.path.hasPrefix("/v1/agent") }.map { "\($0.method) \($0.path)" }
    }

    func queryItem(_ name: String, in request: WalletStubProtocol.Recorded) -> String? {
        var parts = URLComponents()
        parts.percentEncodedQuery = request.query
        return parts.queryItems?.first { $0.name == name }?.value
    }
}

@MainActor
final class SearchEntryScene {
    let app: MeAppFixture
    let search: AppSearch
    let agent = AppAgentSession()
    let destination: RouteDestination
    let canvas: A11yCanvas

    init(app: MeAppFixture, defaults: UserDefaults, query: String?) throws {
        self.app = app
        let runner = app.runner
        let privacy = app.routing.privacy
        let trade = AppTrade(
            network: app.network, config: app.config, privacy: privacy, routing: app.routing, login: app.login,
            credentialsReadable: { runner.credentialsReadable }, track: { _, _ in }
        )
        search = AppSearch(
            network: app.network, config: app.config, privacy: privacy, routing: app.routing, trade: trade,
            restorationDefaults: defaults, credentialsReadable: { runner.credentialsReadable }
        )
        let values: [String: JSONValue] = query.map { ["q": .string($0)] } ?? [:]
        app.router.open(RouteRequest(route: AppSearchRoutes.search, values: values, from: .inApp))
        destination = try XCTUnwrap(app.router.path.last, "Router 没有推入 Search")
        canvas = A11yCanvas(AnyView(
            SearchRouteView(destination: destination)
                .environmentObject(search).environmentObject(app.me).environmentObject(agent)
                .environmentObject(app.config).environmentObject(privacy)
        ), height: 1400)
    }

    var router: Router {
        app.router
    }

    // MARK: - 页面上看到的

    var nodes: [A11yNode] {
        A11yTree.elements(canvas.root)
    }

    var platforms: [String] {
        let prefix = "search.platform."
        return nodes.filter { $0.id.hasPrefix(prefix) }.map { String($0.id.dropFirst(prefix.count)) }
    }

    var selectedPlatforms: [String] {
        let prefix = "search.platform."
        return nodes.filter { $0.id.hasPrefix(prefix) && $0.traits.contains(.selected) }
            .map { String($0.id.dropFirst(prefix.count)) }
    }

    var examples: [A11yNode] {
        nodes.filter { $0.id.hasPrefix("search.agent.example.") }
    }

    /// 外层容器也带标识，榜单、热词按读屏名称找，不依赖标识怎样下传。
    func button(_ label: String) -> A11yNode? {
        nodes.first { $0.isButton && $0.label == label }
    }

    var rank: A11yNode? {
        button(SearchDraftTexts.rankEntry)
    }

    var askAgent: A11yNode? {
        button(SearchDraftTexts.emptyAgentEntry)
    }

    func tap(_ node: A11yNode?, _ name: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let target = try XCTUnwrap(node, "没有\(name)：\n\(A11yTree.dump(nodes))", file: file, line: line)
        XCTAssertTrue(A11yTree.activate(target), "\(name)没有接住点按", file: file, line: line)
        await canvas.pump()
    }

    func tap(id: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await tap(nodes.first { $0.id == id }, id, file: file, line: line)
    }

    func wait(_ message: String, file: StaticString = #filePath, line: UInt = #line,
              until condition: @MainActor () -> Bool) async {
        let met = await canvas.wait { _ in condition() }
        XCTAssertTrue(met, "\(message)：\n\(A11yTree.dump(nodes))", file: file, line: line)
    }

    // MARK: - AI 会话

    /// 与 AgentRouteView 同一组参数取对话。取到的就是用户随后看到的那一个。
    func chat(entry: RouteDestination? = nil) -> AgentChatController {
        agent.resolve(
            client: app.client, owner: app.client.currentOwnership(credentialsReadable: true),
            availability: app.config.agentAccess, entry: entry ?? RouteDestination(route: AppSearchRoutes.agentChat)
        )
    }

    // MARK: - 旧动作

    struct Captured {
        let example: SearchEntryActions.Link
        let empty: SearchEntryActions.Link
        let ranking: SearchEntryActions.Ranking
    }

    /// 页面此刻交给按钮的动作。留住它，等于一次已经排队但还没执行的点按。
    func capture() throws -> Captured {
        let actions = SearchEntryBridge(
            destination: destination, me: app.me, session: agent, config: app.config,
            privacy: app.routing.privacy, trade: search.trade, owner: app.me.currentIdentity
        ).actions
        return Captured(
            example: try XCTUnwrap(actions.examples.first, "前提：AI 示例可用"),
            empty: try XCTUnwrap(actions.empty, "前提：空结果 AI 入口可用"),
            ranking: try XCTUnwrap(actions.ranking, "前提：热销榜可用")
        )
    }

    /// 逐个执行旧动作。每次都立即比较，不把别处的异步导航算进来。
    func assertInert(_ old: Captured, _ when: String, file: StaticString = #filePath, line: UInt = #line) {
        let actions: [(String, @MainActor () -> Void)] = [
            ("AI 示例", { old.example.open() }), ("空结果 AI", { old.empty.open() }),
            ("热销榜", { old.ranking.open("jd") }),
        ]
        for (name, run) in actions {
            let path = router.path.map(\.id)
            let root = router.tabRoot.id
            run()
            XCTAssertEqual(router.path.map(\.id), path, "\(when)，旧的\(name)仍改了导航栈", file: file, line: line)
            XCTAssertEqual(router.tabRoot.id, root, "\(when)，旧的\(name)仍切了 Tab", file: file, line: line)
            XCTAssertFalse(router.consentRequested, "\(when)，旧的\(name)弹出了同意请求", file: file, line: line)
            XCTAssertFalse(agent.isActive, "\(when)，旧的\(name)建了 AI 对话", file: file, line: line)
        }
    }
}

/// 热销榜在契约里未发布。借用 App 自带的 Debug 覆盖让路由表放行，只在建组合的那一刻生效，随后还原。
@MainActor
enum RankRouteRelease {
    static func during<T>(_ build: () throws -> T) throws -> T {
        let info = ProcessInfo.processInfo
        let method = try XCTUnwrap(
            class_getInstanceMethod(object_getClass(info), #selector(getter: ProcessInfo.arguments)),
            "测试设施：取不到启动参数的读取方法"
        )
        let arguments = (info.arguments + [DebugFakeLoginServer.launchArgument]) as NSArray
        let replacement: @convention(block) (AnyObject) -> NSArray = { _ in arguments }
        let original = method_setImplementation(method, imp_implementationWithBlock(replacement))
        let defaults = UserDefaults.standard
        let key = DebugRouteAvailability.defaultsKey
        let previous = defaults.string(forKey: key)
        defaults.set(DiscoveryFeed.ranking, forKey: key)
        defer {
            method_setImplementation(method, original)
            defaults.set(previous, forKey: key)
        }
        return try build()
    }
}

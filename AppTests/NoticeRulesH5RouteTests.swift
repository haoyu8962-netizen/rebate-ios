import BridgeHost
@testable import Couli
import Foundation
import Generated
import Router
import WebKit
import XCTest

/// 公告（Notice）与返利规则（Rules）：契约已在 iOS 发布，经真实 Router 与 RouteViewRegistry.view 要进自有 H5 容器，不落占位页。
@MainActor
final class NoticeRulesH5RouteTests: H5RoutePageCase {
    private struct Case {
        let route: String
        var params: [String: String] = [:]

        var path: String {
            route == "Notice" ? "/notice" : "/rules"
        }

        var values: [String: JSONValue] {
            params.mapValues { .string($0) }
        }
    }

    private static let article = "test_notice_main"
    private static let cases = [
        Case(route: "Notice", params: ["article_id": article]), Case(route: "Notice"), Case(route: "Rules"),
    ]
    private static let detailAndRules = [cases[0], cases[2]]

    private var guardState = GuardState(
        privacyState: .consented, updateState: .ok, sessionState: .guest, environmentSettled: true,
        appVersion: AppWeb.appVersion, isDebugBuild: true
    )

    private func guardedRouter() -> Router {
        Router(
            routes: AppRouting.routeTable, pendingStore: PendingActionStore(backend: MemoryPendingBackend()),
            state: { [unowned self] in guardState }
        )
    }

    // MARK: - 入口与地址

    /// 游客在 App 内打开：不要求登录，按配置基址 + 契约路径 + 参数加载。
    func testGuestOpensOwnedPagesInApp() async throws {
        let base = try await closedOrigin()
        let rig = await makeRig()
        try await apply(rig, base: base + "/app/", trusted: base)
        for (index, item) in Self.cases.enumerated() {
            let label = "\(item.route) \(item.params)"
            await reset(rig)
            let decision = rig.router.open(RouteRequest(route: item.route, values: item.values, from: .inApp))
            XCTAssertEqual(decision.kind, .open, label)
            XCTAssertEqual(rig.router.path.map(\.route), [item.route], label)
            _ = try await mountContainer(rig, label)
            XCTAssertEqual(rig.log.views.count, index + 1, "\(label)：一个页面一个容器")
            try await assertLoaded(rig, base + "/app", path: item.path, query: item.params, label)
        }
    }

    /// 参数值里的保留字符只能是值，不能改路径或多出参数。
    func testArticleIdCannotRewriteTheAddress() async throws {
        let base = try await closedOrigin()
        let rig = await makeRig()
        try await apply(rig, base: base, trusted: base)
        let id = "公告 1&type=x#../rules?y=2"
        rig.router.open(RouteRequest(route: "Notice", values: ["article_id": .string(id)], from: .inApp))
        _ = try await mountContainer(rig, "保留字符")
        try await assertLoaded(rig, base, path: "/notice", query: ["article_id": id], "保留字符")
    }

    /// 游客点深链：走 App 的入站接线。
    func testGuestDeepLinksOpenOwnedPages() async throws {
        let base = try await closedOrigin()
        let rig = await makeRig()
        try await apply(rig, base: base, trusted: base)
        let scheme = try XCTUnwrap(AppRouting.deepLinkConfig.schemes.first)
        for item in Self.detailAndRules {
            await reset(rig)
            var link = try XCTUnwrap(URLComponents(string: "\(scheme)://r/\(item.route)"))
            if !item.params.isEmpty {
                link.queryItems = item.params.map { URLQueryItem(name: $0.key, value: $0.value) }
            }
            rig.app.routing.handle(url: try XCTUnwrap(link.url))
            await waitUntil("\(item.route)：深链没有打开") { rig.router.path.last?.route == item.route }
            _ = try await mountContainer(rig, "深链 \(item.route)")
            try await assertLoaded(rig, base, path: item.path, query: item.params, item.route)
        }
    }

    /// 已登录用户点推送：回查到的路由与参数原样落到页面。
    func testPushLandsOnOwnedPages() async throws {
        let base = try await closedOrigin()
        let rig = await makeRig(account: "user-a")
        try await apply(rig, base: base, trusted: base)
        for item in Self.detailAndRules {
            await reset(rig)
            let landing = PushLanding { [route = item.route, values = item.values] _ in
                .found(route: route, params: values)
            }
            let task = rig.app.routing.handlePush(messageId: "test-message", coldStart: false, using: landing)
            await task?.value
            XCTAssertEqual(rig.router.path.map(\.route), [item.route], "推送 \(item.route)")
            _ = try await mountContainer(rig, "推送 \(item.route)")
            try await assertLoaded(rig, base, path: item.path, query: item.params, item.route)
        }
    }

    // MARK: - 加载不了、重试、返回

    /// 基址缺失：不请求任何地址，显示失败页；配置补上后【重试】用新配置加载；【关闭】出栈并收尾。
    func testMissingBaseShowsErrorThenRetryReadsFreshConfig() async throws {
        let base = try await closedOrigin()
        for item in Self.detailAndRules {
            let rig = await makeRig()
            try await apply(rig, base: nil, trusted: base)
            rig.router.open(RouteRequest(route: item.route, values: item.values, from: .inApp))
            let canvas = try await mountContainer(rig, item.route)
            await waitError(canvas, "\(item.route) 缺基址")
            XCTAssertEqual(rig.log.urls, [], "\(item.route)：缺基址不能加载")

            try await apply(rig, version: 2, base: base + "/v2", trusted: base)
            try await tap("web.error.retry", in: canvas)
            try await assertLoaded(rig, base + "/v2", path: item.path, query: item.params, "\(item.route) 重试")
            try await tap("web.trusted.close", in: canvas)
            await assertClosed(rig, canvas, item.route)
        }
    }

    /// 网络失败：【重试】仍是同一篇公告；页面没有历史时左上返回直接出栈。
    func testFailedLoadRetriesSameArticleAndBackLeaves() async throws {
        let base = try await closedOrigin()
        let rig = await makeRig()
        try await apply(rig, base: base, trusted: base)
        let item = Self.cases[0]
        rig.router.open(RouteRequest(route: item.route, values: item.values, from: .inApp))
        let canvas = try await mountContainer(rig, item.route)
        try await assertLoaded(rig, base, path: item.path, query: item.params, "首次")
        await waitError(canvas, "连接被拒")
        let before = rig.log.currentURLs.count
        try await tap("web.error.retry", in: canvas)
        try await assertLoaded(rig, count: before + 1, base, path: item.path, query: item.params, "重试")
        await waitError(canvas, "再次被拒")

        let back = try XCTUnwrap(A11yTree.element(labelled: "Back", in: canvas.root), "没有返回按钮")
        XCTAssertTrue(A11yTree.activate(back))
        await assertClosed(rig, canvas, "返回")
    }

    // MARK: - 安全边界

    /// 基址不是 https，或不在签名白名单里：都不加载，也不转去第三方页容器。
    func testUntrustedOrInsecureBaseNeverLoads() async throws {
        let base = try await closedOrigin()
        let bad = ["https://evil.example.invalid", base.replacingOccurrences(of: "https://", with: "http://")]
        for item in Self.detailAndRules {
            for (index, address) in bad.enumerated() {
                let label = "\(item.route) 坏基址 \(index)"
                let rig = await makeRig()
                try await apply(rig, base: address, trusted: base)
                rig.router.open(RouteRequest(route: item.route, values: item.values, from: .inApp))
                let canvas = try await mountContainer(rig, label)
                await waitError(canvas, label)
                XCTAssertEqual(rig.log.urls, [], label)
                XCTAssertEqual(rig.router.path.map(\.route), [item.route], label)
            }
        }
    }

    /// 接上页面不放宽桥：游客页能用公开方法，读账号仍要登录。
    func testGuestPageKeepsBridgePermissions() async throws {
        let base = try await closedOrigin()
        let rig = await makeRig()
        try await apply(rig, base: base, trusted: base)
        for item in Self.detailAndRules {
            await reset(rig)
            rig.router.open(RouteRequest(route: item.route, values: item.values, from: .inApp))
            let canvas = try await mountContainer(rig, item.route)
            await waitError(canvas, item.route)
            // 正文换成本地 HTML，来源仍是签名白名单里的页面地址。
            let view = try XCTUnwrap(rig.log.views.last)
            let address = try XCTUnwrap(URL(string: base + item.path))
            view.loadHTMLString("<!doctype html><title>local</title>", baseURL: address)
            await waitUntil("本地页没有载入", timeout: 15) { !view.isLoading && view.url == address }

            let env = try await call(view, "app.getEnv")
            XCTAssertEqual(env, BridgeCode.ok, "\(item.route)：自有页要有桥")
            let user = try await call(view, "auth.getUser")
            XCTAssertEqual(user, BridgeCode.notLoggedIn, "\(item.route)：游客不能读账号")
            XCTAssertTrue(requests("GET", "/v1/me").isEmpty, item.route)

            try await tap("web.trusted.close", in: canvas)
            await assertClosed(rig, canvas, item.route)
        }
    }

    private func call(_ view: WKWebView, _ method: String) async throws -> Int? {
        let reply = try await view.callAsyncJavaScript(
            "return await window.__REBATE_BRIDGE__.postMessage({v: 1, id: method, method: method, params: {}});",
            arguments: ["method": method], in: nil, contentWorld: .page
        )
        return (reply as? [String: Any])?["code"] as? Int
    }

    // MARK: - 守卫不放宽（接页面前后都应通过）

    func testInvalidParametersNeverReachAPage() {
        let router = guardedRouter()
        let bad: [(String, [String: JSONValue])] = [
            ("Notice", ["article_id": .string("")]),
            ("Notice", ["article_id": .integer(1)]),
            ("Notice", ["article_id": .string("n1"), "url": .string("https://evil.example.invalid")]),
            ("Rules", ["article_id": .string("n1")]),
        ]
        for (route, values) in bad {
            for source in [RouteSource.inApp, .deeplink, .push, .bridge] {
                let decision = router.open(RouteRequest(route: route, values: values, from: source))
                XCTAssertEqual(decision.kind, .reject, "\(route) \(values) \(source)")
                XCTAssertEqual(decision.reason, GuardReason.paramsInvalid, "\(route) \(values) \(source)")
                XCTAssertTrue(router.path.isEmpty, "\(route) \(values) \(source)：不能入栈")
            }
        }
    }

    /// 两页不在基本模式、隐私未决、强更次要入口的放行名单里。
    func testPrivacyAndForceUpdateStillBlock() {
        for item in Self.detailAndRules {
            let request = RouteRequest(route: item.route, values: item.values, from: .inApp)
            guardState.update = .ok
            guardState.privacy = .basicMode
            let basic = guardedRouter()
            XCTAssertEqual(basic.open(request).kind, .requireConsent, item.route)
            XCTAssertTrue(basic.path.isEmpty, item.route)
            let link = RouteRequest(route: item.route, values: item.values, from: .deeplink)
            XCTAssertEqual(basic.open(link).reason, GuardReason.basicModeBlocked, item.route)
            XCTAssertTrue(basic.path.isEmpty, item.route)

            guardState.privacy = .notDecided
            let undecided = guardedRouter()
            XCTAssertEqual(undecided.open(request).kind, .deferred, item.route)
            XCTAssertTrue(undecided.path.isEmpty, item.route)

            guardState.privacy = .consented
            guardState.update = .belowMin
            let old = guardedRouter()
            old.enterForceUpdate()
            XCTAssertEqual(old.openFromForceUpdatePage(request).kind, .forceUpdate, item.route)
            XCTAssertFalse(old.path.contains { $0.route == item.route }, item.route)
        }
    }

    /// 接这两页不能顺带放行契约里 iOS 未发布的 H5 路由。
    func testUnreleasedH5RoutesStayBlocked() {
        guardState.session = .phoneBound
        let closed = Routes.all.values.filter { $0.kind == .h5 && $0.sinceIOS == nil }
        for spec in closed {
            let router = guardedRouter()
            let decision = router.open(RouteRequest(route: spec.name, from: .inApp))
            XCTAssertEqual(decision.kind, .upgrade, spec.name)
            XCTAssertFalse(router.path.contains { $0.route == spec.name }, spec.name)
        }
    }
}

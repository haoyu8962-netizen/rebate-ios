import BridgeHost
import ClientCore
@testable import Couli
import Foundation
import Router
import UIKit
import Web
import WebKit
import XCTest

/// F-X-24：通过生产 AppWeb 装配和真实 WKWebView 检查 H5 has() 的输入 methods，防止只改宿主却漏接配置或脚本。
/// 本仓库不包含 H5 SDK；这里读取 SDK 使用的 __REBATE_BRIDGE__.methods，不另造 Swift has()。
@MainActor
final class BridgeDisabledMethodsWebTests: MeTestCase {
    /// N-22：可信源只认验签通过的 bridge_origins。本类的 AppConfig 装测试钥（env test），setConfig 每次现签、version 递增。
    let originsSigner = N22OriginsSigner()
    private(set) var originsVersion = 0

    func testB2B5B6CapabilityListUpdatesOnExistingPageAfterConfigRefresh() async throws {
        let app = makeSigned()
        try await setConfig(app, disabled: ["clipboard.read"])
        let web = await readyWeb(app)
        let controller = web.makeTrustedController(url: nil, fromForceUpdatePage: false, onClose: {})
        defer {
            controller.teardown()
            withExtendedLifetime(web) {}
        }
        let window = host(controller.webView)
        defer { window.isHidden = true }
        let view = controller.webView
        let base = try XCTUnwrap(URL(string: DisabledMethodsFixture.origin + "/fx24"))
        view.loadHTMLString("<!doctype html><title>F-X-24</title>", baseURL: base)
        await waitUntil("测试文档未完成加载") { !view.isLoading && view.url == base }
        try await expectHas(view, method: "clipboard.read", expected: false)
        try await expectHas(view, method: "app.getEnv", expected: true)
        _ = try await view.evaluateJavaScript("window.fx24DocumentMarker = 'same-document'")

        // B5：当前文档和控制器不重建，配置刷新后 has 的输入也必须恢复。
        try await setConfig(app, disabled: [])
        try await expectHas(view, method: "clipboard.read", expected: true)
        // B6：未知但合法的方法名不能禁掉已有能力，也不能被加入声明的方法列表。
        try await setConfig(app, disabled: ["unknown.method"])
        try await expectHas(view, method: "clipboard.read", expected: true)
        try await expectHas(view, method: "unknown.method", expected: false)
        // 从未禁用到禁用：已打开页面不能继续暴露过期的 methods。
        try await setConfig(app, disabled: ["clipboard.read"])
        try await expectHas(view, method: "clipboard.read", expected: false)
        let marker = try await view.evaluateJavaScript("window.fx24DocumentMarker") as? String
        XCTAssertEqual(marker, "same-document", "配置刷新不得靠重载页面达成")
    }

    /// 只改测试注入而漏掉 AppWeb 生产装配也会红；安全的 app.getEnv 经过实际 WK 消息通道与准入。
    func testProductionAppWebRejectsDisabledMethodThroughWebKitMessageChannel() async throws {
        let app = makeSigned()
        try await setConfig(app, disabled: ["app.getEnv"])
        let web = await readyWeb(app)
        let controller = web.makeTrustedController(url: nil, fromForceUpdatePage: false, onClose: {})
        defer {
            controller.teardown()
            withExtendedLifetime(web) {}
        }
        let window = host(controller.webView)
        defer { window.isHidden = true }
        let view = controller.webView
        let base = try XCTUnwrap(URL(string: DisabledMethodsFixture.origin + "/fx24"))
        view.loadHTMLString("<!doctype html><title>F-X-24</title>", baseURL: base)
        await waitUntil("测试文档未完成加载") { !view.isLoading && view.url == base }
        let value = try await view.callAsyncJavaScript(
            "return await window.__REBATE_BRIDGE__.postMessage({v:1,id:'fx24-web',method:'app.getEnv'});",
            arguments: [:], in: nil, contentWorld: .page
        )
        let reply = try XCTUnwrap(value as? [String: Any])
        XCTAssertEqual(reply["code"] as? Int, 90403)
        XCTAssertEqual((reply["data"] as? [String: Any])?["reason"] as? String, "method_disabled")
    }

    /// 同 `make()`，但 AppConfig 装测试钥、运行环境固定 test（setConfig 现签的白名单才能验过）。
    func testWebRouteFollowsVerifiedOriginChangesAndEnvironmentCleanup() async throws {
        let app = makeSigned()
        let web = await readyWeb(app)
        let site = DisabledMethodsFixture.origin
        let alternate = "https://new.example.test"
        func open(_ origin: String) -> GuardDecision {
            web.routing.router.open(RouteRequest(route: RoutePolicy.webPage, values: [
                "url": .string(origin + "/support"),
            ], from: .inApp))
        }
        XCTAssertEqual(open(site).reason, GuardReason.targetNotAllowed)
        try await setConfig(app, disabled: [], origins: [site])
        XCTAssertTrue(open(site).opensPage)
        XCTAssertEqual(open(alternate).reason, GuardReason.targetNotAllowed)
        try await setConfig(app, disabled: [], origins: [alternate])
        XCTAssertEqual(open(site).reason, GuardReason.targetNotAllowed)
        XCTAssertTrue(open(alternate).opensPage)
        try app.config.store.clearForEnvironmentSwitch()
        XCTAssertEqual(open(alternate).reason, GuardReason.targetNotAllowed)
    }

    func testExternalDeepLinkRequiresExactLiveHostWithoutExtendingH5Trust() async throws {
        let app = makeSigned()
        let web = await readyWeb(app)
        func allowed(_ host: String) -> Bool {
            RouteTargetCheck.isAllowed(route: RoutePolicy.externalPage, params: [
                "url": .string("https://" + host + "/info"),
            ], allowlist: web.routing.guardState.targets, source: .deeplink)
        }
        let host = "activity.example.test"
        XCTAssertFalse(allowed(host))
        try await setConfig(app, disabled: [], hosts: [host])
        XCTAssertTrue(allowed(host))
        XCTAssertFalse(allowed("sub." + host))
        XCTAssertFalse(allowed(host + ":8443"))
        XCTAssertFalse(RouteTargetCheck.isAllowed(route: RoutePolicy.webPage, params: [
            "url": .string("https://" + host),
        ], allowlist: web.routing.guardState.targets, source: .inApp))
        try await setConfig(app, disabled: [])
        XCTAssertFalse(allowed(host))
    }

    func makeSigned() -> MeAppFixture {
        MeAppFixture.make(
            suiteName: suiteName, defaults: defaults,
            configSignKeys: originsSigner.keys, configEnvironmentId: { "test" }
        )
    }

    /// 回一份新配置：bridge_origins 为测试钥现签的 {"jws"}（version 每次 +1），并确认它成为可信源。
    func setConfig(
        _ app: MeAppFixture, disabled: [String], origins: [String] = [DisabledMethodsFixture.origin],
        hosts: [String] = [], invite: [String: Any]? = nil
    ) async throws {
        let marker = UUID().uuidString
        originsVersion += 1
        let jws = try originsSigner.jws(version: originsVersion, origins: origins)
        var config: [String: Any] = [
            "dict_version": marker, "bridge_origins": ["jws": jws],
            "bridge_disabled_methods": disabled, "external_hosts": hosts,
        ]
        config["invite"] = invite
        let data = try JSONSerialization.data(withJSONObject: config)
        script.ok("GET /v1/config", try XCTUnwrap(String(bytes: data, encoding: .utf8)))
        app.config.store.onForeground()
        await waitUntil("新配置没有成为生效配置") { app.config.snapshotJson.contains(marker) }
        XCTAssertEqual(app.config.store.trustedOrigins, origins, "现签的 bridge_origins 没有成为可信源")
    }

    // 这些测试直接驱动 WKWebView.load，不经 TrustedWebController.start 的隔离恢复。
    // 冷启动若仍在清理上次账号，先等生产协调器结算，避免把页面装在即将退役的 WKWebView 上。
    func readyWeb(_ app: MeAppFixture) async -> AppWeb {
        let web = makeWeb(app)
        let settled = await web.whenAuthSettled()
        XCTAssertTrue(settled, "可信网页加载前必须已完成会话隔离清理")
        return web
    }

    func makeWeb(_ app: MeAppFixture) -> AppWeb {
        let directory = MeAppFixture.localDirectory(suiteName)
        let tracker = AppTracker(
            privacy: app.routing.privacy, update: app.update, network: app.network,
            environmentReady: { true }, credentialsReadable: { app.runner.credentialsReadable },
            file: ClientFile(name: "fx24-tracker.json", baseDirectory: directory),
            withdrawalRegistry: app.withdrawal, environmentRegistry: app.environmentSwitch
        )
        return AppWeb(
            config: app.config, network: app.network, routing: app.routing, privacy: app.routing.privacy,
            update: app.update, tracker: tracker,
            permissions: AppPermissions(file: ClientFile(name: "fx24-permissions.json", baseDirectory: directory)),
            withdrawalRegistry: app.withdrawal, environmentRegistry: app.environmentSwitch
        )
    }

    func host(_ view: WKWebView) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        let root = UIViewController()
        window.frame = UIScreen.main.bounds
        window.rootViewController = root
        view.frame = root.view.bounds
        root.view.addSubview(view)
        window.isHidden = false
        return window
    }

    func expectHas(_ view: WKWebView, method: String, expected: Bool) async throws {
        let expression = "window.__REBATE_BRIDGE__ ? window.__REBATE_BRIDGE__.methods.indexOf('\(method)') >= 0 : null"
        let deadline = Date().addingTimeInterval(5)
        var actual: Bool?
        repeat {
            actual = try await view.evaluateJavaScript(expression) as? Bool
            if actual == expected {
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        } while Date() < deadline
        XCTAssertEqual(actual, expected, "has(\(method)) 的真实网页能力列表")
    }
}

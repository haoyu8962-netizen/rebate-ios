import BridgeHost
import ClientCore
import Combine
@testable import Couli
import Foundation
import MeCore
import Router
import SwiftUI
import UIKit
import Web
import WebKit
import XCTest

/// 客服出口的系统能力替身：配置与微信状态现取，外跳挂住由用例放行；不碰系统、不联网。
@MainActor
final class CsBridgePorts: CustomerServicePorts {
    private let kf: @MainActor () -> String?
    private let wechat: @MainActor () -> String
    private(set) var attempts: [String] = []
    private var held: [Int: CheckedContinuation<Bool, Never>] = [:]
    private var released = false

    init(kf: @escaping @MainActor () -> String?, wechat: @escaping @MainActor () -> String) {
        self.kf = kf
        self.wechat = wechat
    }

    func finish(_ index: Int, opened: Bool) {
        held.removeValue(forKey: index)?.resume(returning: opened)
    }

    /// 收尾：放行全部挂着的，之后的也不再挂。
    func releaseAll() {
        released = true
        held.keys.sorted().forEach { finish($0, opened: false) }
    }

    func kfUrl() -> String? {
        kf()
    }

    func wechatInstalled() -> String {
        wechat()
    }

    func openExternal(_ url: String) async -> Bool {
        let index = attempts.count
        attempts.append(url)
        guard !released else { return false }
        return await withCheckedContinuation { held[index] = $0 }
    }

    func copy(_: String) -> Bool {
        true
    }

    func openHelp() {}
}

/// 一个在场的自有 H5 页：真实 Router 落点 + 生产 AppWeb 装配 + 真实 TrustedWebScreen / WKWebView + 验签通过的可信源。
/// 页面内容是本地 HTML（loadHTMLString），不请求任何站点。
@MainActor
final class CsBridgeRig {
    static let origin = DisabledMethodsFixture.origin

    let app: MeAppFixture
    let web: AppWeb
    let ports: CsBridgePorts
    let entry: CustomerServiceEntry
    let page: RouteDestination
    let controller: TrustedWebController
    /// 半屏的全部历史（闪一下也算）。
    private(set) var shown: [CsSheet] = []
    private var subscription: AnyCancellable?
    private var window: UIWindow?
    private var closed = false

    init(app: MeAppFixture, web: AppWeb, page: RouteDestination, productionEntry: Bool) {
        self.app = app
        self.web = web
        self.page = page
        let me = app.me
        ports = CsBridgePorts(kf: { [weak me] in me?.kfUrl() }, wechat: { [weak me] in
            me?.wechatInstalled() ?? "unknown"
        })
        entry = productionEntry ? me.cs : CustomerServiceEntry(ports: ports)
        web.customerService = entry
        let router = app.router
        controller = web.makeTrustedController(
            url: nil, fromForceUpdatePage: page.fromForceUpdatePage, container: page.id,
            onClose: { router.close(page) }
        )
        web.routeLifetimes.register(page) { [weak controller] in controller?.teardown() }
        subscription = entry.$sheet.sink { [weak self] sheet in
            if let sheet {
                self?.shown.append(sheet)
            }
        }
    }

    func show() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = UIScreen.main.bounds
        window.rootViewController = UIHostingController(rootView: TrustedWebScreen(controller: controller))
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        self.window = window
        try await load("/help")
        await waitUntil("测试窗口没有到前台") { window.isKeyWindow && scene.activationState == .foregroundActive }
        await settle()
    }

    /// 换一份文档（同一可信源）。
    func load(_ path: String) async throws {
        let base = try XCTUnwrap(URL(string: Self.origin + path))
        let view = controller.webView
        let generation = UUID().uuidString
        view.loadHTMLString(Self.html + "<meta name='cs-page' content='\(generation)'>", baseURL: base)
        await waitUntil("客服测试页没有加载完", timeout: 15) { !view.isLoading && view.url == base }
        let document = try await view.evaluateJavaScript("document.querySelector('meta[name=cs-page]')?.content")
        XCTAssertEqual(document as? String, generation, "同源导航必须已经换成新文档")
        let ready = try await view.evaluateJavaScript("typeof window.__REBATE_BRIDGE__ === 'object'") as? Bool
        XCTAssertEqual(ready, true, "页面没有桥")
    }

    /// 点页面里的【联系客服】。entry 与 context 由页面给，故意带上不该进链接的内容。
    func tap() async throws {
        _ = try await controller.webView.evaluateJavaScript("document.getElementById('cs').click(); true")
    }

    func replies() async throws -> [CsBridgeReply] {
        let text = try await controller.webView.evaluateJavaScript("JSON.stringify(window.csReplies)") as? String
        let object = try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(text).utf8))
        return try XCTUnwrap(object as? [[String: Any]]).map(CsBridgeReply.init)
    }

    func waitReplies(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async throws
        -> [CsBridgeReply] {
        let deadline = Date().addingTimeInterval(5)
        var current = try await replies()
        while current.count < count, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
            current = try await replies()
        }
        XCTAssertEqual(current.count, count, "回包次数", file: file, line: line)
        return current
    }

    func waitAttempt(file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil("没有尝试打开客服", file: file, line: line) { !self.ports.attempts.isEmpty }
    }

    func declaresCustomerService() async throws -> Bool? {
        let script = "window.__REBATE_BRIDGE__.methods.indexOf('cs.open') >= 0"
        return try await controller.webView.evaluateJavaScript(script) as? Bool
    }

    /// 可重复调用（用例里提前收尾 + 统一收尾）。
    func close() {
        guard !closed else { return }
        closed = true
        ports.releaseAll()
        subscription = nil
        controller.teardown()
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    private static let html = """
    <!doctype html><title>help</title><button id="cs">contact</button><script>
    window.csReplies = []; var taps = 0;
    document.getElementById('cs').addEventListener('click', function () {
      taps += 1;
      window.__REBATE_BRIDGE__.postMessage({v: 1, id: 'cs-' + taps, method: 'cs.open', params: {
        entry: 'page-entry', context: {uid: 'user-a', phone: '13800138000', url: 'https://other.example.test'}
      }}).then(function (reply) { window.csReplies.push(reply); });
    });
    </script>
    """
}

struct CsBridgeReply {
    let id: String?
    let code: Int?
    let data: [String: Any]?

    init(_ body: [String: Any]) {
        id = body["id"] as? String
        code = body["code"] as? Int
        data = body["data"] as? [String: Any]
    }

    var opened: Bool? {
        data?["opened"] as? Bool
    }
}

/// 组装 `CsBridgeRig` 的用例基类。
@MainActor
class CustomerServiceBridgeTestCase: MeTestCase {
    private let signer = N22OriginsSigner()
    private var version = 0

    func rig(
        account: String? = "user-a", decision: String = "consented", kf: String? = MeSamples.kf,
        disabled: [String] = [], readonlyPage: Bool = false, productionEntry: Bool = false
    ) async throws -> CsBridgeRig {
        let app = MeAppFixture.make(
            suiteName: suiteName, defaults: defaults, account: account, decision: decision,
            configSignKeys: signer.keys, configEnvironmentId: { "test" }
        )
        try await setConfig(app, kf: kf, disabled: disabled)
        let web = makeWeb(app)
        let settled = await web.whenAuthSettled()
        XCTAssertTrue(settled, "夹具前提：没有待清理的网页数据")
        if readonlyPage {
            app.router.path = [RouteDestination(route: "Help", readonly: true)]
        } else {
            app.router.open(RouteRequest(route: "Help", from: .inApp))
        }
        let page = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(page.route, "Help")
        if decision == "consented" {
            XCTAssertEqual(page.readonly, readonlyPage, "夹具前提")
            await waitUntil("夹具前提：强更检查已通过") {
                web.callerState(fromForceUpdatePage: false).update == BridgeUpdateState.supported
            }
        }
        let rig = CsBridgeRig(app: app, web: web, page: page, productionEntry: productionEntry)
        addTeardownBlock { @MainActor in rig.close() }
        try await rig.show()
        return rig
    }

    private func setConfig(_ app: MeAppFixture, kf: String?, disabled: [String]) async throws {
        version += 1
        let marker = UUID().uuidString
        var object = try signer.configObject(marker: marker, version: version, origins: [CsBridgeRig.origin])
        object["bridge_disabled_methods"] = disabled
        if let kf {
            object["kf"] = ["url": kf]
        }
        script.ok("GET /v1/config", try N22OriginsSigner.text(object))
        app.config.store.onForeground()
        await waitUntil("配置没有生效") { app.config.snapshotJson.contains(marker) }
        XCTAssertEqual(app.config.store.trustedOrigins, [CsBridgeRig.origin])
        XCTAssertEqual(app.me.kfUrl(), kf)
    }

    private func makeWeb(_ app: MeAppFixture) -> AppWeb {
        let directory = MeAppFixture.localDirectory(suiteName)
        let tracker = AppTracker(
            privacy: app.routing.privacy, update: app.update, network: app.network,
            environmentReady: { true }, credentialsReadable: { app.runner.credentialsReadable },
            file: ClientFile(name: "cs-tracker.json", baseDirectory: directory),
            withdrawalRegistry: app.withdrawal, environmentRegistry: app.environmentSwitch
        )
        // 每个组合一份待清理记录；清理一律报失败，页面停在隔离态，不会按可信地址重新联网加载。
        var auth = TrustedWebAuthDependencies(
            dataStore: .nonPersistent(),
            pendingFile: directory.appendingPathComponent("cs-\(version)/pending.json")
        )
        auth.clear = { _, _, _ in false }
        return AppWeb(
            config: app.config, network: app.network, routing: app.routing, privacy: app.routing.privacy,
            update: app.update, tracker: tracker,
            permissions: AppPermissions(file: ClientFile(name: "cs-permissions.json", baseDirectory: directory)),
            withdrawalRegistry: app.withdrawal, environmentRegistry: app.environmentSwitch, auth: auth
        )
    }
}

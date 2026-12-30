import ClientCore
@testable import Couli
import Foundation
import Router
import SwiftUI
import Web
import WebKit
import XCTest

/// 可信 WebView 的真实加载地址（系统 KVO）。只看，不换导航代理，也不改产品策略。
@MainActor
final class H5RouteLoadLog {
    private(set) var views: [WKWebView] = []
    private var loads: [(view: WKWebView, url: URL)] = []
    private var observations: [NSKeyValueObservation] = []

    /// 全部容器的地址，含退役旧容器卸载用的 about:blank。
    var urls: [URL] {
        loads.map(\.url)
    }

    /// 只看最新容器：旧容器出栈后异步载入空白页，不能算成新页面的加载。最新容器自己变成空白页仍会记下。
    var currentURLs: [URL] {
        guard let current = views.last else { return [] }
        return loads.filter { $0.view === current }.map(\.url)
    }

    func watch(_ view: WKWebView) {
        views.append(view)
        observations.append(view.observe(\.url, options: [.new]) { [weak self] view, _ in
            MainActor.assumeIsolated {
                if let url = view.url {
                    self?.loads.append((view, url))
                }
            }
        })
    }
}

/// 与外壳同一种承载：真实导航栈，页面只从 RouteViewRegistry.view 取。
private struct H5RouteStage: View {
    @ObservedObject var router: Router

    var body: some View {
        NavigationStack(path: $router.path) {
            Color.clear
                .accessibilityElement()
                .accessibilityIdentifier("h5.stage.root")
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: RouteDestination.self) { RouteViewRegistry.view(for: $0) }
        }
    }
}

@MainActor
struct H5RouteRig {
    let app: MeAppFixture
    let web: AppWeb
    let log: H5RouteLoadLog
    let signer: N22OriginsSigner

    var router: Router {
        app.router
    }

    var page: AnyView {
        AnyView(H5RouteStage(router: router).environmentObject(router).environmentObject(web))
    }
}

/// 真实 AppRouting / AppConfig（现签白名单）/ AppWeb / WKWebView。地址都指向本机已关闭的端口，不访问外部网络。
@MainActor
class H5RoutePageCase: LoginRateLimitWaitPageCase {
    /// 本机刚关掉的端口：https 连接立即被拒，容器走自己的加载失败页。
    func closedOrigin() async throws -> String {
        let server = try DisabledMethodsPageServer()
        try await server.start()
        let origin = server.origin.replacingOccurrences(of: "http://", with: "https://")
        server.stop()
        return origin
    }

    func makeRig(account: String? = nil) async -> H5RouteRig {
        let signer = N22OriginsSigner()
        // 每个组合用自己的配置缓存：上一个组合的白名单版本不能影响这一个。
        let name = suiteName + "." + UUID().uuidString
        let directory = MeAppFixture.localDirectory(name)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let app = MeAppFixture.make(
            suiteName: name, defaults: defaults, account: account,
            configSignKeys: signer.keys, configEnvironmentId: { "test" }
        )
        let log = H5RouteLoadLog()
        var auth = TrustedWebAuthDependencies(
            dataStore: .nonPersistent(), pendingFile: directory.appendingPathComponent("h5-routes-pending.json")
        )
        auth.configureWebView = { log.watch($0) }
        let tracker = AppTracker(
            privacy: app.routing.privacy, update: app.update, network: app.network,
            environmentReady: { true }, credentialsReadable: { app.runner.credentialsReadable },
            file: ClientFile(name: "h5-routes-tracker.json", baseDirectory: directory),
            withdrawalRegistry: app.withdrawal, environmentRegistry: app.environmentSwitch
        )
        let web = AppWeb(
            config: app.config, network: app.network, routing: app.routing, privacy: app.routing.privacy,
            update: app.update, tracker: tracker,
            permissions: AppPermissions(file: ClientFile(name: "h5-routes-permissions.json", baseDirectory: directory)),
            withdrawalRegistry: app.withdrawal, environmentRegistry: app.environmentSwitch, auth: auth
        )
        await waitUntil("强更检查没有结果") { app.update.routerStatus == .finished(.ok) }
        return H5RouteRig(app: app, web: web, log: log, signer: signer)
    }

    /// 经生产拉取与验签让一份配置生效。`base` 为 nil 时配置里没有 h5_base_url。
    func apply(_ rig: H5RouteRig, version: Int = 1, base: String?, trusted: String) async throws {
        let marker = "h5-routes-\(version)"
        var object = try rig.signer.configObject(marker: marker, version: version, origins: [trusted])
        object["h5_base_url"] = base
        script.ok("GET /v1/config", try N22OriginsSigner.text(object))
        if version == 1 {
            rig.app.config.startIfSettled(.settled)
        } else {
            rig.app.config.store.onForeground()
        }
        await waitUntil("配置 \(marker) 没有生效") {
            N22OriginsSigner.object(rig.app.config.snapshotJson)["dict_version"] as? String == marker
        }
        XCTAssertEqual(rig.app.config.store.trustedOrigins, [trusted], "夹具前提：白名单验签通过")
    }

    private weak var mountedRouter: Router?
    private var verifiedViews = 0

    /// 同一 App 连续打开公告与规则时，复用外壳的同一导航栈，等前一页退出后再打开下一页。
    func reset(_ rig: H5RouteRig) async {
        rig.router.path = []
        guard mountedRouter === rig.router, let canvas else { return }
        let returned = await canvas.wait { nodes in
            nodes.contains { $0.id == "h5.stage.root" }
                && !nodes.contains { $0.id == "web.trusted.close" }
                && rig.log.views.last?.window == nil
        }
        XCTAssertTrue(returned, "上一个容器没有退出导航栈")
        XCTAssertEqual(rig.web.routeLifetimes.registeredCount, 0, "上一个容器没有收尾")
    }

    private func stage(_ rig: H5RouteRig) -> A11yCanvas {
        if mountedRouter === rig.router, let canvas {
            return canvas
        }
        canvas?.close()
        let host = A11yCanvas(rig.page)
        mountedRouter = rig.router
        canvas = host
        verifiedViews = 0
        return host
    }

    /// 等待真实导航栈展示新页面，并且一次打开只能新建一个可信容器。
    func mountContainer(_ rig: H5RouteRig, _ label: String) async throws -> A11yCanvas {
        let canvas = stage(rig)
        verifiedViews += 1
        let settled = await canvas.wait { nodes in
            nodes.contains { $0.id == "web.trusted.close" || $0.id == "route.placeholder.name" }
        }
        XCTAssertTrue(settled, "\(label)：没有页面出现")
        XCTAssertNil(A11yTree.node("route.placeholder.name", in: canvas.root), "\(label)：落到占位页")
        _ = try XCTUnwrap(A11yTree.node("web.trusted.close", in: canvas.root), "\(label)：没有进入自有 H5 容器")
        let view = try XCTUnwrap(rig.log.views.last, "\(label)：没有建可信 WebView")
        // 无障碍树可能先于 UIKit 挂载出现：限时等挂上，再按原条件断言。
        _ = await canvas.wait(4) { _ in view.window === canvas.window }
        XCTAssertEqual(rig.log.views.count, verifiedViews, "\(label)：一次打开只能建一个可信 WebView")
        XCTAssertTrue(view.window === canvas.window, "\(label)：可信 WebView 不在页面上")
        XCTAssertEqual(rig.web.routeLifetimes.registeredCount, 1, "\(label)：容器要随路由出栈")
        return canvas
    }

    /// 当前容器最近一次加载 = 基址 + 路径 + 参数（查询值按解码后比较）。
    func assertLoaded(_ rig: H5RouteRig, count: Int = 1, _ base: String, path: String, query: [String: String],
                      _ label: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        await waitUntil("\(label)：没有发起第 \(count) 次加载", timeout: 10, file: file, line: line) {
            rig.log.currentURLs.count >= count
        }
        let url = try XCTUnwrap(rig.log.currentURLs.last, file: file, line: line)
        var parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false), file: file, line: line)
        let sent = (parts.queryItems ?? []).map { [$0.name, $0.value ?? ""] }
        XCTAssertEqual(sent.sorted { $0[0] < $1[0] }, query.sorted { $0.key < $1.key }.map { [$0.key, $0.value] },
                       label, file: file, line: line)
        parts.query = nil
        XCTAssertEqual(parts.string, base + path, label, file: file, line: line)
    }

    func waitError(_ canvas: A11yCanvas, _ label: String) async {
        let shown = await canvas.wait(15) { nodes in nodes.contains { $0.id == "web.error.retry" && $0.isElement } }
        XCTAssertTrue(shown, "\(label)：没有可重试的失败页")
    }

    /// 页面真正出栈：导航栈空、容器注销、回到栈底。
    /// 容器的 close() 有意推迟到下一轮主线程任务（先让 nav.close 的回包交回页面），所以限时等到，再逐项断言。
    func assertClosed(_ rig: H5RouteRig, _ canvas: A11yCanvas, _ label: String) async {
        _ = await canvas.wait(2) { _ in rig.router.path.isEmpty && rig.web.routeLifetimes.registeredCount == 0 }
        XCTAssertTrue(rig.router.path.isEmpty, "\(label)：没有出栈")
        XCTAssertEqual(rig.web.routeLifetimes.registeredCount, 0, "\(label)：容器没有收尾")
        let left = await canvas.wait { nodes in !nodes.contains { $0.id == "web.trusted.close" } }
        XCTAssertTrue(left, "\(label)：容器还在页面上")
    }
}

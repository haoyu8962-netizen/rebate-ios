import BridgeHost
@testable import Couli
import os
import SwiftUI
@testable import Web
import WebKit
import XCTest

@MainActor
final class TrustedWebDisplayTests: WebViewTestCase {
    /// 与 H5 共用样式相同，标题和正文基于 rem，配色由根节点的 data-theme 选择。
    private static let document = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
    <style>
    :root { --font-size-body: 1.0625rem; --text: #28251f }
    :root[data-theme="dark"] { --text: #ffffff }
    body { color:var(--text); font-size:var(--font-size-body) }
    #text { display:block; height:1em; } #picture { width:80px; height:80px; }
    </style></head>
    <body><span id="text">商品说明</span><div id="picture"></div><input id="draft"></body></html>
    """

    private let light = TrustedWebDisplay(dark: false, scaledBodyPercent: 100)
    private let large = TrustedWebDisplay(dark: true, scaledBodyPercent: 235)

    private func makeWeb(origin: String, allow: @escaping @Sendable () -> Bool = { true }) -> TrustedWebController {
        TrustedWebController(
            url: nil, appVersion: AppWeb.appVersion,
            hostFactory: { ui in
                BridgeHost(
                    protocol: {
                        BridgeProtocol(trustedOrigins: [], linkPatterns: [:], shareDomains: [],
                                       extraOriginAllowed: { $0 == origin && allow() })
                    },
                    caller: {
                        BridgeCallerState(
                            privacy: BridgePrivacy.consented,
                            accountKey: nil,
                            update: BridgeUpdateState.supported
                        )
                    },
                    services: FakeBridgeServices(), ui: ui, awaitUpdate: { BridgeUpdateState.supported }
                )
            },
            onOpenExternal: { _ in }, onClose: {}
        )
    }

    func testScalingRoundsAndCapsAtTwoHundredPercent() {
        XCTAssertEqual(large.fontPercent, 200)
        XCTAssertEqual(TrustedWebDisplay(dark: true, scaledBodyPercent: 82.4).fontPercent, 82)
        for value in [CGFloat.nan, .infinity, -.infinity, 0, -12] {
            XCTAssertEqual(TrustedWebDisplay(dark: false, scaledBodyPercent: value), light)
        }
    }

    func testSwiftUIAppearanceChangesUpdateActualTextButKeepArtworkDraftAndDocument() async throws {
        let origin = "https://h5.example.test"
        let controller = makeWeb(origin: origin)
        defer { controller.teardown() }
        let view = controller.webView
        let screen = TrustedWebScreen(controller: controller)
        let host = UIHostingController(rootView: screen.environment(\.colorScheme, .light).dynamicTypeSize(.large))
        hostController(host)
        view.loadHTMLString(Self.document, baseURL: URL(string: origin + "/page"))
        try await expect(view, theme: "light", percent: 100)
        let size = try await evaluate(view, "document.getElementById('text').offsetHeight")
        XCTAssertEqual(size as? Int, 17)
        let serial = controller.documentSerial
        _ = try await evaluate(view, "document.getElementById('draft').value = 'milk'")
        host.rootView = screen.environment(\.colorScheme, .dark).dynamicTypeSize(.accessibility5)
        try await expect(view, theme: "dark", percent: 200)
        try await waitFor(view, "getComputedStyle(document.body).color === 'rgb(255, 255, 255)'", "网页颜色")
        try await waitFor(view, "document.getElementById('text').offsetHeight === 34", "实际正文放大两倍")
        try await waitFor(view, "document.getElementById('picture').offsetWidth === 80", "图片保持原宽")
        host.rootView = screen.environment(\.colorScheme, .light).dynamicTypeSize(.large)
        try await expect(view, theme: "light", percent: 100)
        try await waitFor(view, "document.getElementById('draft').value === 'milk'", "页面草稿仍在")
        XCTAssertEqual(controller.documentSerial, serial)
        XCTAssertTrue(controller.webView === view)
        XCTAssertEqual(view.pageZoom, 1)
    }

    // #24 test-change：网页内容有自己的手势和读屏树。禁用时直接断言 WKWebView，不能只查上层 SwiftUI。
    func testDisabledWebPageBlocksTouchesAndAccessibilityWithoutReplacingDocument() async throws {
        let origin = "https://h5.example.test"
        let controller = makeWeb(origin: origin)
        defer { controller.teardown() }
        let view = controller.webView
        let screen = TrustedWebScreen(controller: controller)
        let host = UIHostingController(rootView: screen.disabled(false))
        hostController(host)
        view.loadHTMLString(Self.document, baseURL: URL(string: origin + "/page"))
        try await waitUntil { view.url?.path == "/page" && !view.isLoading }
        let serial = controller.documentSerial
        _ = try await evaluate(view, "document.getElementById('draft').value = 'milk'")
        XCTAssertTrue(view.isUserInteractionEnabled)
        XCTAssertFalse(view.accessibilityElementsHidden)
        for disabled in [true, false, true, false] {
            host.rootView = screen.disabled(disabled)
            try await waitUntil {
                view.isUserInteractionEnabled != disabled && view.accessibilityElementsHidden == disabled
            }
            XCTAssertTrue(view === controller.webView)
            XCTAssertEqual(controller.documentSerial, serial)
            let value = try await evaluate(view, "document.getElementById('draft').value")
            XCTAssertEqual(value as? String, "milk")
        }
    }

    func testReloadAndBackForwardUseLatestHostAppearance() async throws {
        let server = try DisabledMethodsPageServer()
        try await server.start()
        defer { server.stop() }
        let controller = makeWeb(origin: server.origin)
        defer { controller.teardown() }
        let view = controller.webView
        host(view)
        controller.setDisplay(light)
        view.load(URLRequest(url: try XCTUnwrap(URL(string: server.origin + "/a"))))
        try await expect(view, theme: "light", percent: 100, path: "/a")
        view.load(URLRequest(url: try XCTUnwrap(URL(string: server.origin + "/b"))))
        try await expect(view, theme: "light", percent: 100, path: "/b")
        controller.setDisplay(large)
        try await expect(view, theme: "dark", percent: 200)
        _ = try XCTUnwrap(view.goBack())
        try await expect(view, theme: "dark", percent: 200, path: "/a")
        controller.setDisplay(light)
        _ = try XCTUnwrap(view.goForward())
        try await expect(view, theme: "light", percent: 100, path: "/b")
        let serial = controller.documentSerial
        view.reload()
        try await waitUntil { controller.documentSerial > serial && !view.isLoading }
        try await expect(view, theme: "light", percent: 100, path: "/b")
    }

    func testNoWritesAfterOriginRevocationSignOutOrTeardown() async throws {
        let origin = "https://h5.example.test"
        let trust = OSAllocatedUnfairLock(initialState: true)
        let controller = makeWeb(origin: origin) { trust.withLock { $0 } }
        let view = controller.webView
        host(view)
        controller.setDisplay(light)
        view.loadHTMLString(Self.document, baseURL: URL(string: origin + "/page"))
        try await expect(view, theme: "light", percent: 100)
        try await waitUntil { !view.isLoading }
        trust.withLock { $0 = false }
        controller.setDisplay(large)
        try await expectUnchanged(view)
        trust.withLock { $0 = true }
        controller.authIsolate()
        controller.applyDisplayToDocument()
        try await expectUnchanged(view)
        controller.teardown()
        controller.setDisplay(light)
        XCTAssertEqual(controller.currentDisplay, large)
    }

    private func expectUnchanged(_ view: WKWebView) async throws {
        let state = try await evaluate(
            view,
            "[document.documentElement.dataset.theme, document.documentElement.style.fontSize]"
        )
        XCTAssertEqual(state as? [String], ["light", "100%"])
    }

    private func expect(_ view: WKWebView, theme: String, percent: Int, path: String? = nil) async throws {
        let page = path.map { "location.pathname === '\($0)' && " } ?? ""
        try await waitFor(
            view, page + """
            document.readyState === 'complete' && document.documentElement.dataset.theme === '\(theme)' &&
            document.documentElement.style.fontSize === '\(percent)%'
            """, "\(theme) \(percent)%"
        )
    }
}

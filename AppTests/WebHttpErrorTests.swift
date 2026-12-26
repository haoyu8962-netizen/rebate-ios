import BridgeHost
@testable import Couli
import Foundation
@testable import Web
import WebKit
import XCTest

/// 可信容器里自己的页面服务回 4xx / 5xx：显示可重试的错误页，不把服务器的错误正文摆给用户。真实 WKWebView 对本机回环服务。
@MainActor
final class WebHttpErrorTests: WebViewTestCase {
    private func makeController(_ server: DisabledMethodsPageServer, path: String) -> TrustedWebController {
        let origin = server.origin
        let controller = TrustedWebController(
            url: URL(string: origin + path), appVersion: AppWeb.appVersion,
            hostFactory: { ui in
                BridgeHost(
                    protocol: {
                        BridgeProtocol(trustedOrigins: [], linkPatterns: [:], shareDomains: [],
                                       extraOriginAllowed: { $0 == origin })
                    },
                    caller: {
                        BridgeCallerState(
                            privacy: BridgePrivacy.consented, accountKey: nil, update: BridgeUpdateState.supported
                        )
                    },
                    services: FakeBridgeServices(), ui: ui, awaitUpdate: { BridgeUpdateState.supported }
                )
            },
            onOpenExternal: { _ in }, onClose: {}
        )
        host(controller.webView)
        return controller
    }

    func testServerErrorShowsTheRetryPageAndRetryRecovers() async throws {
        for status in [404, 502] {
            let server = try DisabledMethodsPageServer()
            try await server.start()
            defer { server.stop() }
            server.setStatus(status, for: "/page")
            let controller = makeController(server, path: "/page")
            defer { controller.teardown() }
            controller.start()
            try await waitUntil { controller.loadFailed && !controller.webView.isLoading }
            try await Task.sleep(nanoseconds: 200_000_000)
            XCTAssertTrue(controller.loadFailed, "\(status)：随后的取消回调不收回失败态")
            XCTAssertNil(controller.webView.url, "\(status)：错误正文没有提交成文档")

            server.setStatus(nil, for: "/page")
            controller.retry()
            try await waitUntil { controller.webView.url?.path == "/page" && !controller.webView.isLoading }
            XCTAssertFalse(controller.loadFailed)
        }
    }

    func testErrorsInsideThePageDoNotReplaceIt() async throws {
        let server = try DisabledMethodsPageServer()
        try await server.start()
        defer { server.stop() }
        server.setStatus(500, for: "/api")
        let controller = makeController(server, path: "/page")
        defer { controller.teardown() }
        controller.start()
        try await waitUntil { controller.webView.url?.path == "/page" && !controller.webView.isLoading }
        let status = try await controller.webView.callAsyncJavaScript(
            "return (await fetch('/api')).status;", arguments: [:], in: nil, contentWorld: .page
        ) as? Int
        XCTAssertEqual(status, 500)
        XCTAssertFalse(controller.loadFailed, "接口报错由页面自己处理")
    }
}

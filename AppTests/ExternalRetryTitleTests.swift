@testable import Couli
import Foundation
import Generated
import SwiftUI
import UIKit
@testable import Web
import WebKit
import XCTest

/// 03 §5.1 G-22 / G-82、AC-S1-131。标题取 WebScreens 实际传给 NavBar 的 displayHost。
/// 重试中间态必须在 retry() 返回时就满足，不能等下一次失败把主机名重新补回来。
@MainActor
final class ExternalRetryTitleTests: WebViewTestCase {
    func testFreshVisitStaysUntitledUntilFailureOrCommit() throws {
        let page = try RetryPage()
        defer { page.controller.teardown() }
        let controller = page.controller
        XCTAssertNil(controller.host)
        XCTAssertEqual(controller.displayHost, "")
        controller.start()
        XCTAssertFalse(controller.unavailable)
        XCTAssertFalse(controller.loadFailed)
        XCTAssertEqual(controller.displayHost, "")
        page.assertNoRouteChange()
    }

    func testFirstFailureKeepsOnlyHostDuringEachRetryBeforeAnyReply() throws {
        let page = try RetryPage()
        defer { page.controller.teardown() }
        let controller = page.controller
        controller.start()
        XCTAssertFalse(controller.unavailable)
        XCTAssertNil(controller.host)
        for reason in [URLError.Code.notConnectedToInternet, .cannotFindHost] {
            controller.webView(controller.webView, didFailProvisionalNavigation: nil, withError: URLError(reason))
            XCTAssertTrue(controller.loadFailed)
            XCTAssertEqual(controller.displayHost, "outside.invalid")
            controller.retry()
            XCTAssertFalse(controller.loadFailed)
            XCTAssertFalse(controller.unavailable)
            XCTAssertEqual(controller.displayHost, "outside.invalid", "重试期间标题只保留主机名")
            page.assertNoRouteChange()
        }
    }

    func testFirstUnavailableVisitKeepsItsHostWhenRulesReturnForRetry() throws {
        let page = try RetryPage()
        defer { page.controller.teardown() }
        let initialRules = page.recorder.patterns
        page.recorder.patterns = nil
        let controller = page.controller
        controller.start()
        XCTAssertTrue(controller.unavailable)
        XCTAssertEqual(controller.displayHost, "outside.invalid")
        page.recorder.patterns = initialRules
        controller.retry()
        XCTAssertFalse(controller.unavailable)
        XCTAssertFalse(controller.loadFailed)
        XCTAssertEqual(controller.displayHost, "outside.invalid")
        page.assertNoRouteChange()
    }

    func testCommittedDocumentKeepsItsOwnHostThroughLaterFailureAndRetry() async throws {
        let page = try RetryPage()
        defer { page.controller.teardown() }
        let controller = page.controller
        let view = controller.webView
        // 由原容器的 didCommit 接收本地 HTML 的主机，不直接设置 controller.host。
        view.navigationDelegate = controller
        host(view)
        let committed = "https://committed.invalid/catalog?from=inside"
        try await load(view, html: "external-page", base: committed)
        view.navigationDelegate = page
        XCTAssertEqual(controller.host, "committed.invalid")
        XCTAssertEqual(controller.displayHost, "committed.invalid")
        controller.webView(view, didFail: nil, withError: URLError(.notConnectedToInternet))
        XCTAssertTrue(controller.loadFailed)
        XCTAssertEqual(controller.displayHost, "committed.invalid")
        controller.retry()
        XCTAssertFalse(controller.loadFailed)
        XCTAssertFalse(controller.unavailable)
        XCTAssertEqual(controller.displayHost, "committed.invalid")
        XCTAssertEqual(view.url?.absoluteString, committed)
        page.assertNoRouteChange()
    }

    /// 单独核对重试请求。仅在导航策略回调记录 WebKit 收到的地址，立即取消，不等待网络结果。
    func testRetryPreservesOriginalAddressWithoutRoutingAway() async throws {
        let address = "https://outside.invalid/example?from=sample&view=compact"
        let page = try RetryPage(address)
        defer { page.controller.teardown() }
        let controller = page.controller
        host(controller.webView)
        controller.start()
        try await waitUntil { !page.requests.isEmpty && !controller.webView.isLoading }
        XCTAssertEqual(page.requests, [address])
        controller.webView(controller.webView, didFailProvisionalNavigation: nil, withError: URLError(.cannotFindHost))
        XCTAssertTrue(controller.loadFailed)
        XCTAssertEqual(controller.displayHost, "outside.invalid")
        controller.retry()
        try await waitUntil { page.requests.count >= 2 }
        XCTAssertEqual(page.requests, [address, address])
        page.assertNoRouteChange()
    }
}

/// 保留原容器的启动与重试判定。对测试地址的所有实际导航在 WebKit 策略阶段一律取消。
@MainActor
private final class RetryPage: NSObject, WKNavigationDelegate {
    let recorder = ExternalWebContainerTests.ExternalRecorder()
    private let url: URL
    private var closed = 0
    private(set) var requests: [String] = []
    lazy var controller = ExternalWebController(
        url: url, appVersion: AppWeb.appVersion, deps: recorder.deps()
    ) { [weak self] in
        self?.closed += 1
    }

    init(_ address: String = "https://outside.invalid:8443/example?from=sample#part") throws {
        url = try XCTUnwrap(URL(string: address))
        super.init()
        controller.webView.navigationDelegate = self
    }

    func webView(
        _: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        requests.append(action.request.url?.absoluteString ?? "")
        decisionHandler(.cancel)
    }

    func assertNoRouteChange(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(closed, 0, file: file, line: line)
        XCTAssertEqual(recorder.searches, 0, file: file, line: line)
        XCTAssertTrue(recorder.products.isEmpty, file: file, line: line)
        XCTAssertNil(controller.notice, file: file, line: line)
        XCTAssertFalse(controller.tornDown, file: file, line: line)
    }
}

extension ExternalRetryTitleTests {
    /// 用户点原生重试时暂停 WebKit 导航决定，拍下中间态。随后只交给原容器一份包内的 HTML。
    func testRetryBarKeepsFirstHostUntilAnotherLocalDocumentCommits() async throws {
        try A11yTree.enable(self)
        let address = "https://outside.invalid/example?from=sample"
        let page = try RetryPage(address)
        let controller = page.controller
        let view = controller.webView
        let pending = HeldRetryNavigation()
        defer {
            pending.cancel()
            controller.teardown()
        }
        let host = UIHostingController(rootView: ExternalWebScreen(controller: controller, subtitle: nil))
        hostController(host)
        let root = try XCTUnwrap(host.view)
        let window = try XCTUnwrap(root.window)
        controller.start()
        try await waitUntil { !page.requests.isEmpty && !view.isLoading }
        XCTAssertEqual(page.requests, [address])
        XCTAssertNil(controller.host)
        XCTAssertEqual(controller.displayHost, "")
        controller.webView(view, didFailProvisionalNavigation: nil, withError: URLError(.cannotFindHost))
        let retry = try await retryButton(in: root)
        try checkRetryBar(in: window, expected: "outside.invalid")

        view.navigationDelegate = pending
        XCTAssertTrue(A11yTree.activate(retry))
        try await waitUntil {
            pending.isHolding && !A11yTree.elements(root).contains { $0.id == "web.error.retry" }
        }
        keepRetryBar(window, name: "external-retry-before-commit")
        XCTAssertTrue(pending.isHolding)
        XCTAssertEqual(pending.addresses, [address])
        XCTAssertFalse(controller.loadFailed || controller.unavailable)
        XCTAssertEqual(controller.displayHost, "outside.invalid")
        try checkRetryBar(in: window, expected: "outside.invalid")
        page.assertNoRouteChange()

        pending.cancel()
        try await waitUntil { !view.isLoading }
        view.navigationDelegate = controller
        let destination = "https://committed.invalid/catalog?from=inside"
        try await load(view, html: "external-page", base: destination)
        try await waitUntil { A11yTree.elements(root).contains { $0.isHeader && $0.label == "committed.invalid" } }
        keepRetryBar(window, name: "external-retry-after-commit")
        XCTAssertEqual(controller.host, "committed.invalid")
        XCTAssertEqual(controller.displayHost, "committed.invalid")
        XCTAssertEqual(view.url?.absoluteString, destination)
        try checkRetryBar(in: window, expected: "committed.invalid")
        page.assertNoRouteChange()
    }

    private func retryButton(in root: UIView) async throws -> A11yNode {
        try await waitUntil {
            A11yTree.elements(root).contains { $0.isButton && $0.id == "web.error.retry" }
        }
        let buttons = A11yTree.elements(root).filter { $0.isButton && $0.id == "web.error.retry" }
        XCTAssertEqual(buttons.count, 1)
        let button = try XCTUnwrap(buttons.first)
        XCTAssertFalse(button.traits.contains(.notEnabled))
        return button
    }

    private func checkRetryBar(in window: UIWindow, expected: String) throws {
        let root = try XCTUnwrap(window.rootViewController?.view)
        let elements = A11yTree.elements(root)
        let bar = elements.filter { $0.inside("web.external.navbar") }
        let titles = bar.filter(\.isHeader)
        XCTAssertEqual(titles.map(\.label), [expected], A11yTree.dump(elements))
        let title = try XCTUnwrap(titles.first)
        XCTAssertTrue(window.bounds.intersects(title.frame))
        let close = bar.filter { $0.isButton && $0.id == "web.external.close" }
        XCTAssertEqual(close.count, 1)
        let exit = try XCTUnwrap(close.first)
        XCTAssertEqual(exit.label, try XCTUnwrap(DefaultTexts.text("external_page.close")))
        XCTAssertFalse(exit.traits.contains(.notEnabled))
        XCTAssertTrue(window.bounds.intersects(exit.frame))
        XCTAssertGreaterThanOrEqual(exit.frame.width, 44)
        XCTAssertGreaterThanOrEqual(exit.frame.height, 44)
        XCTAssertLessThanOrEqual(title.frame.maxX, exit.frame.minX)
        let addressParts = ["https://", "/example", "/catalog", "from=", "?", "#"]
        for node in bar {
            XCTAssertFalse(addressParts.contains { node.label.contains($0) || node.value.contains($0) })
        }
    }

    private func keepRetryBar(_ window: UIWindow, name: String) {
        let attachment = XCTAttachment(image: ProductVisualRender.image(window))
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// 仅用于重试中的观察窗口。没有允许请求的分支。退出时将未决回调取消一次。
@MainActor
private final class HeldRetryNavigation: NSObject, WKNavigationDelegate {
    private var decision: (@MainActor @Sendable (WKNavigationActionPolicy) -> Void)?
    private(set) var addresses: [String] = []

    var isHolding: Bool {
        decision != nil
    }

    func webView(
        _: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        addresses.append(action.request.url?.absoluteString ?? "")
        guard addresses.count == 1 else {
            decisionHandler(.cancel)
            return
        }
        decision = decisionHandler
    }

    func cancel() {
        let reply = decision
        decision = nil
        reply?(.cancel)
    }
}

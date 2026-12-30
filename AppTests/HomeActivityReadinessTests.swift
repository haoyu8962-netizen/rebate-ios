@testable import Couli
import Foundation
import Generated
import Home
import HomeCore
import Router
import SwiftUI
import UIKit
import XCTest

/// 仅拦本组测试的图片。等页面真的请求了图片再检查灰底，避免用固定的图片延时制造竞态。
private final class HeldActivityArtwork: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var pending: [String: HeldActivityArtwork] = [:]

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "img.example.test" && request.url?.path.hasPrefix("/held-activity/") == true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.withLock { Self.pending[url.absoluteString] = self }
    }

    override func stopLoading() {
        guard let url = request.url else { return }
        Self.lock.withLock {
            if Self.pending[url.absoluteString] === self {
                Self.pending[url.absoluteString] = nil
            }
        }
    }

    static func waiting(_ url: String) -> Bool {
        lock.withLock { pending[url] != nil }
    }

    static func finish(_ key: String, png: Data?) {
        guard let job = lock.withLock({ pending.removeValue(forKey: key) }) else { return }
        guard let png, let url = job.request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "image/png"])
        else {
            job.client?.urlProtocol(job, didFailWithError: URLError(.cannotLoadFromNetwork))
            return
        }
        job.client?.urlProtocol(job, didReceive: response, cacheStoragePolicy: .notAllowed)
        job.client?.urlProtocol(job, didLoad: png)
        job.client?.urlProtocolDidFinishLoading(job)
    }
}

@MainActor
final class HomeActivityReadinessTests: HomeAppTestCase {
    private let url = "https://img.example.test/held-activity/\(UUID().uuidString).png"

    private func launched() async throws -> HomeAppFixture {
        let items: [[String: Any]] = [
            ["image": url, "alt": "纯图活动", "action": ["route": "Search", "params": ["q": "牛奶"]]],
            ["title": "文字活动", "action": ["route": "Help"]],
        ]
        let section: [String: Any] = [
            "id": "promos", "type": "activity_entry", "version": 1, "props": [:] as [String: Any],
            "data_source": ["kind": "static", "items": items],
        ]
        let fixture = make(port: TestHomePort(page: TestHomePort.page(version: 61, ids: [], extra: [section])))
        await fixture.launch()
        let group = try XCTUnwrap(fixture.controller.state.section("promos"))
        XCTAssertEqual(group.items.count, 2)
        XCTAssertNil(group.items.first?.title)
        XCTAssertNotNil(group.items.first?.imageTicket)
        XCTAssertNil(group.items.last?.imageTicket)
        return fixture
    }

    private func enabled(_ nodes: [A11yNode], _ name: String) -> [A11yNode] {
        nodes.filter { $0.isButton && !$0.traits.contains(.notEnabled) && $0.label.contains(name) }
    }

    func testGrayPlaceholderIsNotAnActionButImageStillLoadsAndOpensItsOwnTarget() async throws {
        try A11yTree.enable(self)
        URLProtocol.registerClass(HeldActivityArtwork.self)
        defer {
            HeldActivityArtwork.finish(url, png: nil)
            URLProtocol.unregisterClass(HeldActivityArtwork.self)
        }
        let fixture = try await launched()
        let canvas = A11yCanvas(AnyView(HomeSduiScreen(controller: fixture.controller)), width: 320)
        defer { canvas.close() }
        let requested = await canvas.wait { nodes in
            HeldActivityArtwork.waiting(self.url) && !self.enabled(nodes, "文字活动").isEmpty
        }
        XCTAssertTrue(requested, "不可点击时也必须发起图片加载，不能隐藏后永远无法恢复")
        let pending = A11yTree.elements(canvas.root)
        XCTAssertTrue(enabled(pending, "纯图活动").isEmpty, "图片未返回时不应有可激活的空白按钮")
        let text = try XCTUnwrap(enabled(pending, "文字活动").first)
        XCTAssertTrue(A11yTree.activate(text))
        XCTAssertEqual(fixture.router.path.last?.route, "Help")
        fixture.router.path.removeAll()

        HeldActivityArtwork.finish(url, png: OrderVisualImages.stripes())
        let ready = await canvas.wait { nodes in !self.enabled(nodes, "纯图活动").isEmpty }
        XCTAssertTrue(ready, "加载完成后才允许点击纯图活动")
        let actions = enabled(A11yTree.elements(canvas.root), "纯图活动")
        XCTAssertEqual(actions.count, 1)
        let action = try XCTUnwrap(actions.first)
        XCTAssertTrue(A11yTree.activate(action))
        XCTAssertEqual(fixture.router.path.last?.route, "Search")
        XCTAssertEqual(fixture.router.path.last?.params, ["q": .string("牛奶")])
    }

    func testImageFailureRejectsPreviouslyRenderedTicketWhileTextEntryStillWorks() async throws {
        let fixture = try await launched()
        let controller = fixture.controller
        let image = try XCTUnwrap(controller.state.section("promos")?.items.first?.imageTicket)
        controller.imageLoaded(image, ok: true)
        await controller.whenIdle()
        let ticket = try XCTUnwrap(controller.state.section("promos")?.items.first?.tap)
        controller.open(ticket)
        XCTAssertEqual(fixture.router.path.last?.route, "Search", "前提是票据原本有效")
        fixture.router.path.removeAll()

        controller.imageLoaded(image, ok: false)
        await controller.whenIdle()
        controller.open(ticket)
        XCTAssertTrue(fixture.router.path.isEmpty, "图片失败后即使旧按钮回调迟到也不跳转")
        fixture.router.path.removeAll()
        let text = try XCTUnwrap(controller.state.section("promos")?.items.last?.tap)
        controller.open(text)
        XCTAssertEqual(fixture.router.path.last?.route, "Help", "相邻文字活动无需等待图片")
    }

    func testPendingArtworkCannotNavigateThroughControllerBeforeAnySuccessfulLoad() async throws {
        let fixture = try await launched()
        let controller = fixture.controller
        let item = try XCTUnwrap(controller.state.section("promos")?.items.first)
        if let ticket = item.tap {
            controller.open(ticket)
        }
        XCTAssertTrue(fixture.router.path.isEmpty, "未加载不能通过已有回调绕过按钮限制")
        fixture.router.path.removeAll()
        let image = try XCTUnwrap(item.imageTicket)
        controller.imageLoaded(image, ok: true)
        await controller.whenIdle()
        let loaded = try XCTUnwrap(controller.state.section("promos")?.items.first?.tap)
        controller.open(loaded)
        XCTAssertEqual(fixture.router.path.last?.params["q"], .string("牛奶"))
    }
}

@testable import Couli
import DesignSystem
import Foundation
import ProductSearch
import Router
import Search
import SwiftUI
import UIKit
import XCTest

extension SearchObscuredTests {
    func testInterruptedAnnouncementCannotMoveFocusButANewCompletedOneCan() async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try await screen.beginPaging()
        try await screen.failPage()
        finish(Tail.failure, successful: false)
        await screen.canvas.pump()
        XCTAssertTrue(screen.retryFocusRequests.isEmpty, "播报未成功不能当作播完")
        XCTAssertEqual(screen.snapshot.loadMoreError?.code, 50001)
        try await restart(screen)
        try await failWithoutTrace(screen, request: 3)
        finish("加载失败", successful: true)
        await waitUntil("新一轮的不同文案正常完成后要能移焦") { !screen.retryFocusRequests.isEmpty }
        XCTAssertEqual(screen.retryFocusRequests, [Tail.focusID])
    }

    func testSameTextWithoutTraceDoesNotLetOlderCompletionConsumeNewWait() async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try await screen.beginPaging()
        try await failWithoutTrace(screen, request: 2)
        // A 仍未播完，用户主动重试。B 的编号同样为空，系统只返回相同文字和是否成功。
        try await restart(screen)
        try await failWithoutTrace(screen, request: 3)
        finish("加载失败", successful: true)
        await screen.canvas.pump()
        XCTAssertTrue(screen.retryFocusRequests.isEmpty, "不可把 A 的迟到成功通知认作 B 的结束")
        XCTAssertEqual(screen.visits.count, 3)
        // 新错误不能永久失去可达性。不给第二个事件，要求 B 自己的兜底起效。
        await waitUntil("同文案歧义应由本次等待的兜底移焦", timeout: 12) { !screen.retryFocusRequests.isEmpty }
        XCTAssertEqual(screen.retryFocusRequests, [Tail.focusID])
        finish("加载失败", successful: true)
        await screen.canvas.pump(0.2)
        XCTAssertEqual(screen.retryFocusRequests, [Tail.focusID])
        XCTAssertEqual(screen.visits.count, 3)
    }

    private func restart(_ screen: Tail) async throws {
        let button = try screen.element(Tail.focusID)
        guard button.label == "重试", button.isButton, !button.traits.contains(.notEnabled) else {
            return XCTFail("原错误应支持重试")
        }
        XCTAssertTrue(A11yTree.activate(button))
        await screen.held(3)
        await screen.waitFor(Tail.loadingID)
        XCTAssertNil(screen.snapshot.loadMoreError)
        XCTAssertEqual(try screen.query(3), try screen.query(2))
    }

    private func failWithoutTrace(_ screen: Tail, request: Int) async throws {
        A11yPostTap.clear()
        let body = #"{"code":50001,"msg":"","data":{},"trace_id":""}"#
        try screen.release(request, with: .http(status: 200, body: body, headers: [:]))
        await screen.waitFor(Tail.focusID)
        let failure = try XCTUnwrap(screen.snapshot.loadMoreError)
        XCTAssertEqual(failure.code, 50001)
        XCTAssertTrue(failure.traceId.isEmpty)
        XCTAssertEqual(try screen.element("search.loadMoreError").label, "加载失败")
        let post = await A11yAudit.waitAnnouncement(containing: "加载失败")
        XCTAssertEqual(post?.text, "加载失败")
        XCTAssertEqual(post?.queued, false)
        XCTAssertEqual(A11yPostTap.announcements.filter { $0.text == "加载失败" }.count, 1)
        XCTAssertTrue(screen.retryFocusRequests.isEmpty)
    }

    func testPoppingSearchBeforeTheCompletionDoesNotFocusTheOldRetry() async throws {
        let screen = try await openPoppableSearch()
        defer { screen.close() }
        try await screen.beginPaging()
        try await screen.failPage()
        A11yPostTap.clear()
        screen.app.router.path.removeAll()
        let gone = await screen.canvas.wait { nodes in
            nodes.contains { $0.id == "obscured.returned" && $0.isElement } &&
                !nodes.contains { $0.id == Tail.focusID && $0.isElement }
        }
        XCTAssertTrue(gone, A11yTree.dump(screen.nodes))
        XCTAssertFalse(screen.page.controller.retry(), "退出路由应同步终止旧搜索")
        finish(Tail.failure, successful: true)
        await screen.canvas.pump()
        XCTAssertTrue(screen.app.router.path.isEmpty)
        XCTAssertEqual(screen.visits.count, 2)
        XCTAssertTrue(screen.retryFocusRequests.isEmpty)
        XCTAssertFalse(A11yPostTap.announcements.contains { $0.text == Tail.failure })
    }

    /// 既有夹具用常量导航栈。单独换成绑定 Router.path 的栈，确保返回时 SearchView 也实际消失。
    private func openPoppableSearch() async throws -> Tail {
        try A11yTree.enable(self)
        A11yAudit.installTap(self, voiceOver: true)
        script.ok("GET /v1/config", Tail.config())
        script.on("GET " + Tail.path, .hold)
        let app = make(account: nil)
        await app.loadConfig()
        let search = AppSearch(network: app.network, config: app.config, privacy: app.routing.privacy,
                               routing: app.routing, restorationDefaults: defaults, credentialsReadable: { true })
        app.router.open(RouteRequest(
            route: "Search",
            values: ["q": .string(Tail.keyword), "platform": .string("taobao")],
            from: .inApp
        ))
        let destination = try XCTUnwrap(app.router.path.last)
        XCTAssertEqual(destination.route, "Search")
        let page = search.searchPage(destination)
        let probe = A11yProbes()
        let root = PoppableSearch(router: app.router, page: page)
        let canvas = A11yCanvas(AnyView(root), width: 390, height: 1400, probe: probe.probe)
        let screen = Tail(app: app, search: search, page: page, canvas: canvas, probe: probe)
        await screen.waitFor("search.loading")
        await screen.held(1)
        A11yPostTap.clear()
        return screen
    }
}

private struct PoppableSearch: View {
    @ObservedObject var router: Router
    let page: SearchPageConfig

    var body: some View {
        NavigationStack(path: $router.path) {
            Text(verbatim: "本机返回位置")
                .accessibilityIdentifier("obscured.returned")
                .navigationDestination(for: RouteDestination.self) { destination in
                    if destination.route == "Search" {
                        SearchView(config: page)
                    }
                }
        }
    }
}

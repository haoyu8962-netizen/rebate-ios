@testable import Couli
import DesignSystem
import Foundation
import ProductSearch
import Router
import Search
import UIKit
import XCTest

extension SearchObscuredTests {
    /// 对照 testSameTextWithoutTraceDoesNotLetOlderCompletionConsumeNewWait。
    /// A、B 两条相同的实际播报均已被中断，不能再把 B 当成漏了完成通知。
    func testBothIdenticalAnnouncementsInterruptedCannotRefocusRetryAfterTimeout() async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try await screen.beginPaging()
        let round = screen.snapshot.queryRound
        let routes = screen.app.router.path
        try await postFailureWithoutTrace(screen, request: 2)
        // 不给 A 发结束通知，在 A 尚未结束时由用户主动发起 B。
        try await activateOriginalRetry(screen, request: 3)
        try await postFailureWithoutTrace(screen, request: 3)
        finish("加载失败", successful: false)
        finish("加载失败", successful: false)
        await screen.canvas.pump()
        XCTAssertTrue(screen.retryFocusRequests.isEmpty, "中断不是播完，不能立即移焦")

        // 覆盖原 8 秒兜底并留出一次主线程布局。焦点探针保留全部请求，不能只看最后的焦点。
        await quietWindow(8.5)
        await screen.canvas.pump()
        XCTAssertTrue(screen.retryFocusRequests.isEmpty, "两条同文案均已中断，不能再超时移焦")
        XCTAssertEqual(screen.app.router.path, routes)
        XCTAssertEqual(screen.snapshot.queryRound, round)
        XCTAssertEqual(screen.snapshot.phase, .content)
        XCTAssertEqual(screen.snapshot.loadMoreError?.code, 50001)
        XCTAssertEqual(screen.snapshot.items.compactMap { $0["title"] as? String }, [Tail.title(1)])
        XCTAssertEqual(screen.visits.count, 3)
        XCTAssertEqual(try screen.element("search.loadMoreError").label, "加载失败")
        XCTAssertEqual(A11yPostTap.announcements.filter { $0.text == "加载失败" }.count, 1)
        try await activateOriginalRetry(screen, request: 4)
        try screen.release(4, with: Tail.results([2]))
        try await screen.assertEnd([1, 2], count: 4)
        XCTAssertTrue(screen.retryFocusRequests.isEmpty)
    }

    private func postFailureWithoutTrace(_ screen: Tail, request: Int) async throws {
        A11yPostTap.clear()
        let body = #"{"code":50001,"msg":"","data":{},"trace_id":""}"#
        try screen.release(request, with: .http(status: 200, body: body, headers: [:]))
        await screen.waitFor(Tail.focusID)
        let error = try XCTUnwrap(screen.snapshot.loadMoreError)
        XCTAssertEqual(error.code, 50001)
        XCTAssertTrue(error.traceId.isEmpty)
        XCTAssertEqual(try screen.element("search.loadMoreError").label, "加载失败")
        let spoken = await A11yAudit.waitAnnouncement(containing: "加载失败")
        XCTAssertEqual(spoken?.text, "加载失败")
        XCTAssertEqual(spoken?.queued, false)
        XCTAssertEqual(A11yPostTap.announcements.filter { $0.text == "加载失败" }.count, 1)
        XCTAssertTrue(screen.retryFocusRequests.isEmpty)
    }

    private func activateOriginalRetry(_ screen: Tail, request: Int) async throws {
        let button = try screen.element(Tail.focusID)
        guard button.isButton, button.label == "重试", !button.traits.contains(.notEnabled) else {
            return XCTFail("中断播报不能妨碍用户主动重试")
        }
        XCTAssertTrue(A11yTree.activate(button))
        await screen.held(request)
        await screen.waitFor(Tail.loadingID)
        XCTAssertNil(screen.snapshot.loadMoreError)
        XCTAssertEqual(try screen.query(request), try screen.query(2))
    }
}

@testable import Couli
import DesignSystem
import Foundation
import ProductSearch
import Search
import SwiftUI
import UIKit
import XCTest

/// app-search §2、读屏要求与 BR-TEXT-14 表 C。只激活搜索页的重试或翻页按钮。
@MainActor
final class SearchTailTests: MeTestCase {
    private typealias Tail = SearchTailHarness

    func testSlowNextPageRendersExactlyOneSkeletonAndQueuesLoadingOnce() async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try await screen.beginPaging()
        let round = screen.snapshot.queryRound
        let first = try screen.card(0, number: 1)
        let loading = try screen.element(Tail.loadingID)
        XCTAssertEqual(loading.label, "加载中")
        XCTAssertFalse(loading.isButton)
        XCTAssertEqual(screen.stops.filter { $0 == "加载中" }.count, 1)
        XCTAssertGreaterThanOrEqual(loading.frame.minY, first.maxY - 1)
        let announcement = await A11yAudit.waitAnnouncement(containing: "加载中")
        XCTAssertEqual(announcement?.text, "加载中")
        XCTAssertEqual(announcement?.queued, true)
        for _ in 0..<3 {
            XCTAssertFalse(screen.page.controller.loadMore())
            XCTAssertFalse(screen.page.controller.retry())
            await screen.canvas.pump(0.1)
        }
        XCTAssertEqual(screen.visits.count, 2)
        XCTAssertEqual(A11yPostTap.announcements.filter { $0.text == "加载中" }.count, 1)
        try screen.assertFirstCard(first)
        try checkSkeleton(screen, after: first, frame: loading.frame)
        try screen.release(2, with: Tail.results([2]))
        try await screen.assertEnd([1, 2], count: 2)
        try screen.assertFirstCard(first)
        let second = try screen.card(1, number: 2)
        XCTAssertGreaterThanOrEqual(try screen.element("search.end").frame.minY, second.maxY - 1)
        XCTAssertEqual(screen.snapshot.queryRound, round)
        XCTAssertFalse(screen.stops.contains("加载中"))
    }

    func testGenericFailureReadsTraceOnceBeforeFocusAndRetriesTheSameCursor() async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try await screen.beginPaging()
        let first = try screen.card(0, number: 1)
        let round = screen.snapshot.queryRound
        try await screen.failPage()
        try screen.assertFirstCard(first)
        XCTAssertGreaterThanOrEqual(try screen.element("search.loadMoreError").frame.minY, first.maxY - 1)
        A11yAudit.finishAnnouncement("加载中")
        await screen.canvas.pump(0.15)
        XCTAssertTrue(screen.retryFocusRequests.isEmpty)
        A11yAudit.finishAnnouncement(Tail.failure)
        await waitUntil("翻页错误播完后未请求移焦到重试") { !screen.retryFocusRequests.isEmpty }
        A11yAudit.finishAnnouncement(Tail.failure)
        await screen.canvas.pump(0.15)
        XCTAssertEqual(screen.retryFocusRequests, [Tail.focusID])
        XCTAssertEqual(A11yPostTap.announcements.filter { $0.text?.contains("6789ab") == true }.count, 1)
        XCTAssertEqual(screen.visits.count, 2)
        let retry = try screen.element(Tail.focusID)
        guard retry.isButton, retry.label == "重试", !retry.traits.contains(.notEnabled) else {
            return XCTFail("本轮重试不可用")
        }
        A11yPostTap.clear()
        XCTAssertTrue(A11yTree.activate(retry))
        await screen.held(3)
        await screen.waitFor(Tail.loadingID)
        screen.excludeTail(except: [Tail.loadingID])
        XCTAssertEqual(try screen.query(3), try screen.query(2))
        XCTAssertFalse(screen.page.controller.retry())
        XCTAssertFalse(screen.page.controller.loadMore())
        try screen.assertFirstCard(first)
        try screen.release(3, with: Tail.results([2]))
        try await screen.assertEnd([1, 2], count: 3)
        XCTAssertEqual(screen.snapshot.queryRound, round)
        try screen.assertFirstCard(first)
        XCTAssertFalse(screen.stops.contains(Tail.failure))
    }

    func testMissingCompletionStillRequestsRetryFocusOnce() async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try await screen.beginPaging()
        try await screen.failPage()
        await waitUntil("丢失播报结束通知时应兜底移焦", timeout: 12) {
            !screen.retryFocusRequests.isEmpty
        }
        A11yAudit.finishAnnouncement(Tail.failure)
        await screen.canvas.pump()
        XCTAssertEqual(screen.retryFocusRequests, [Tail.focusID])
        XCTAssertEqual(screen.visits.count, 2)
    }

    func testRateLimitKeepsSpecificTextAndBlocksAllRetryPaths() async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try await screen.beginPaging()
        let first = try screen.card(0, number: 1)
        try await screen.failPage(code: 42901, title: "操作太频繁，请稍后再试（6789ab）")
        try screen.assertFirstCard(first)
        XCTAssertTrue(screen.snapshot.blocked)
        XCTAssertTrue(try screen.element(Tail.focusID).traits.contains(.notEnabled))
        XCTAssertFalse(screen.page.controller.retry())
        XCTAssertFalse(screen.page.controller.loadMore())
        XCTAssertFalse(screen.page.controller.submit("新条件"))
        await screen.canvas.pump()
        XCTAssertEqual(screen.visits.count, 2)
        XCTAssertEqual(screen.snapshot.keyword, Tail.keyword)
        XCTAssertEqual(screen.snapshot.loadMoreError?.code, 42901)
    }

    func testSearchDisabledRefreshesAndFallsBackWithoutRetryingTheOldPlatform() async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try await screen.beginPaging()
        let configCount = requests("GET", "/v1/config").count
        script.ok("GET /v1/config", Tail.config(taobao: "off"))
        let data = #"{"reason":"search_disabled","platform":"taobao"}"#
        try screen.release(2, with: .envelope(code: 50304, data: data, headers: [:]))
        await screen.held(3)
        await waitUntil("平台停搜后要刷新配置") { self.requests("GET", "/v1/config").count > configCount }
        let fallback = try screen.query(3)
        XCTAssertEqual(fallback["q"], Tail.keyword)
        XCTAssertEqual(fallback["platform"], "jd")
        XCTAssertNil(fallback["cursor"])
        try screen.release(3, with: Tail.results([3], platform: "jd"))
        try await screen.assertEnd([3], count: 3)
        XCTAssertEqual(screen.snapshot.platform, "jd")
        XCTAssertFalse(screen.snapshot.tabs.contains("taobao"))
        XCTAssertEqual(screen.snapshot.notice?.textKey, "error.50304.search_disabled")
        XCTAssertTrue(screen.stops.contains { $0.contains("淘宝暂不提供搜索") && $0.contains("6789ab") })
        XCTAssertFalse(screen.stops.contains("重试"))
        XCTAssertTrue(screen.retryFocusRequests.isEmpty)
    }

    func testFirstPageFailureRetriesWithoutCursorAndEmptyIsNotEndOfList() async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try screen.release(1, with: .envelope(code: 50001, data: "{}", headers: [:]))
        await screen.waitFor("search.error")
        XCTAssertEqual(screen.snapshot.phase, .error)
        XCTAssertEqual(screen.snapshot.error?.code, 50001)
        screen.excludeTail()
        XCTAssertFalse(screen.nodes.contains { $0.id.hasPrefix("search.card.") || $0.id == "search.empty" })
        let announcement = await A11yAudit.waitAnnouncement(containing: "6789ab")
        let spoken = try XCTUnwrap(announcement?.text)
        XCTAssertEqual(announcement?.queued, false)
        XCTAssertTrue(screen.stops.contains(spoken))
        XCTAssertFalse(spoken.contains("stub-trace-"))
        A11yAudit.finishAnnouncement(spoken)
        let retries = screen.nodes.filter { $0.isElement && $0.isButton && $0.label == "重试" }
        guard retries.count == 1, let retry = retries.first else { return XCTFail(A11yTree.dump(screen.nodes)) }
        XCTAssertTrue(A11yTree.activate(retry))
        await screen.held(2)
        await screen.waitFor("search.loading")
        XCTAssertEqual(try screen.query(2), try screen.query(1))
        XCTAssertNil(try screen.query(2)["cursor"])
        screen.excludeTail()
        try screen.release(2, with: Tail.results([]))
        await screen.waitFor("search.empty")
        XCTAssertEqual(screen.snapshot.phase, .empty)
        XCTAssertTrue(screen.snapshot.items.isEmpty)
        XCTAssertFalse(screen.page.controller.retry())
        XCTAssertFalse(screen.page.controller.loadMore())
        await screen.canvas.pump()
        screen.excludeTail()
        XCTAssertFalse(screen.stops.contains("重试"))
        XCTAssertFalse(screen.nodes.contains { $0.id == "search.error" })
        XCTAssertEqual(screen.visits.count, 2)
    }

    func testReplacingKeywordWhilePagingDropsThePreviousResponse() async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try await screen.beginPaging()
        let round = screen.snapshot.queryRound
        let replacement = "新样例水杯"
        screen.page.input = replacement
        XCTAssertTrue(screen.page.controller.submit(replacement))
        await screen.held(3)
        await screen.waitFor("search.loading")
        screen.excludeTail()
        XCTAssertEqual(screen.snapshot.queryRound, round + 1)
        XCTAssertEqual(try screen.query(3)["q"], replacement)
        XCTAssertNil(try screen.query(3)["cursor"])
        try screen.release(3, with: Tail.results([3]))
        await screen.waitFor("search.end")
        let shown = try XCTUnwrap(screen.snapshot.shownSeq)
        try screen.release(2, with: .envelope(code: 50001, data: "{}", headers: [:]))
        try await screen.assertEnd([3], count: 3)
        XCTAssertEqual(screen.snapshot.shownSeq, shown)
        XCTAssertEqual(screen.snapshot.keyword, replacement)
        XCTAssertFalse(A11yPostTap.announcements.contains { $0.text?.contains("6789ab") == true })
        XCTAssertTrue(screen.retryFocusRequests.isEmpty)
    }

    func testPreviousFailureCompletionDoesNotMoveFocusInANewRound() async throws {
        let screen = try await Tail.open(self)
        defer { screen.close() }
        try await screen.beginPaging()
        try await screen.failPage()
        let round = screen.snapshot.queryRound
        screen.page.input = "替换商品"
        XCTAssertTrue(screen.page.controller.submit(screen.page.input))
        await screen.held(3)
        await screen.waitFor("search.loading")
        try screen.release(3, with: Tail.results([3], more: true))
        await screen.held(4)
        await screen.waitFor(Tail.loadingID)
        XCTAssertEqual(screen.snapshot.queryRound, round + 1)
        A11yAudit.finishAnnouncement(Tail.failure)
        await screen.canvas.pump(0.15)
        XCTAssertTrue(screen.retryFocusRequests.isEmpty)
        A11yPostTap.clear()
        let body = #"{"code":50001,"msg":"","data":{},"trace_id":"tail-round-two-00fedcba"}"#
        let current = "加载失败（fedcba）"
        try screen.release(4, with: .http(status: 200, body: body, headers: [:]))
        await screen.waitFor(Tail.focusID)
        XCTAssertEqual(try screen.element("search.loadMoreError").label, current)
        let post = await A11yAudit.waitAnnouncement(containing: "fedcba")
        XCTAssertEqual(post?.text, current)
        XCTAssertEqual(post?.queued, false)
        A11yAudit.finishAnnouncement(Tail.failure)
        await screen.canvas.pump(0.15)
        XCTAssertTrue(screen.retryFocusRequests.isEmpty)
        A11yAudit.finishAnnouncement(current)
        await waitUntil("新轮播报完成后仍应正常移焦") { !screen.retryFocusRequests.isEmpty }
        XCTAssertEqual(screen.retryFocusRequests, [Tail.focusID])
        XCTAssertEqual(screen.visits.count, 4)
    }
}

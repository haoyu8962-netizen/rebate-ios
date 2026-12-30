@testable import Couli
import Foundation
import ProductSearch
import Search
import UIKit
import XCTest

/// 首屏错误与翻页错误遵守同一播报顺序。系统通知没有请求编号，只带文案和完成标记。
/// 全程保留两次真实播报和移焦请求，不能靠重开价格半屏清掉前一条的等待记录。
extension SearchPriceOwnershipTests {
    func testLateFirstPriceCompletionCannotFocusTheSecondIdenticalError() async throws {
        let host = try await screen()
        defer { host.close() }
        let text = try await firstPriceError(host)
        try await secondPriceError(host, text: text)

        // 两条都已发出。第一条迟到的完成不能被刚挂载的第二个错误视图领走。
        A11yAudit.finishAnnouncement(text)
        await host.canvas.pump()
        assertFocus(host, [])
        assertSpoken(text, count: 2)
        try await expectCompletedRetry(host, text: text, previousCount: 0)
        A11yAudit.finishAnnouncement(text)
        await host.canvas.pump()
        assertFocus(host, [retryID])
        try await retrySecondPrice(host, text: text, focus: [retryID])
    }

    func testInterruptedPriceErrorCannotRefocusAfterFallbackButManualRetryWorks() async throws {
        let host = try await screen()
        defer { host.close() }
        let text = try await firstPriceError(host)
        let shown = try XCTUnwrap(host.snapshot.shownSeq)
        interruptPriceError(text)
        await host.canvas.pump()
        assertFocus(host, [])
        // 给足现有八秒兜底及一次主线程布局，防止只取消即时移焦。
        await quietWindow(8.5)
        await host.canvas.pump()
        assertFocus(host, [])
        assertSpoken(text, count: 1)
        XCTAssertEqual(host.snapshot.phase, .error)
        XCTAssertEqual(host.snapshot.shownSeq, shown)
        XCTAssertEqual(host.snapshot.conditions, applied)
        XCTAssertEqual(host.requests.count, 2)
        try await retrySameQuery(host, count: 2)
        assertFocus(host, [])
    }

    func testInterruptedSecondPriceErrorCannotBorrowTheFirstCompletionOrFallback() async throws {
        let host = try await screen()
        defer { host.close() }
        let text = try await firstPriceError(host)
        try await secondPriceError(host, text: text)
        let shown = try XCTUnwrap(host.snapshot.shownSeq)
        A11yAudit.finishAnnouncement(text)
        await host.canvas.pump()
        assertFocus(host, [])
        interruptPriceError(text)
        await host.canvas.pump()
        assertFocus(host, [])
        await quietWindow(8.5)
        await host.canvas.pump()
        XCTAssertEqual(host.snapshot.shownSeq, shown)
        try await retrySecondPrice(host, text: text, focus: [])
    }

    func testFinishedFirstPriceErrorLetsNextIdenticalErrorFocusOnItsOwnCompletion() async throws {
        let host = try await screen()
        defer { host.close() }
        let text = try await firstPriceError(host)
        try await expectCompletedRetry(host, text: text, previousCount: 0)
        try await secondPriceError(host, text: text, focus: [retryID])
        // 第一轮早已结束。第二轮的一次完成应立即移焦，不应再等第三条或兜底。
        try await expectCompletedRetry(host, text: text, previousCount: 1)
        try await retrySecondPrice(host, text: text, focus: [retryID, retryID])
    }

    private func firstPriceError(_ host: Host) async throws -> String {
        let held = try await waiting(host)
        let text = try await failHeld(held, on: host)
        try await visibleFailure(host, text: text, count: 2)
        XCTAssertEqual(host.snapshot.queryRound, 2)
        XCTAssertEqual(host.snapshot.conditions, applied)
        return text
    }

    private var secondConditions: SearchConditions {
        SearchConditions(keyword: applied.keyword, platform: "taobao", priceMinFen: 5000, priceMaxFen: 10000)
    }

    private func secondPriceError(_ host: Host, text: String, focus: [String] = []) async throws {
        let shown = try XCTUnwrap(host.snapshot.shownSeq)
        let first = try XCTUnwrap(host.requests.last)
        try await openNewDraft(host)
        assertSpoken(text, count: 1)
        assertFocus(host, focus)
        let confirm = try XCTUnwrap(A11yTree.node("search.price.confirm", in: host.canvas.root))
        XCTAssertFalse(confirm.traits.contains(.notEnabled))
        XCTAssertTrue(A11yTree.activate(confirm))
        let loading = await host.canvas.wait { nodes in
            guard host.requests.count == 3, let current = host.requests.last else { return false }
            let closed = host.canvas.window.rootViewController?.presentedViewController == nil
            return closed && !host.page.showsPriceSheet && host.snapshot.phase == .loading &&
                WalletStubProtocol.heldIds.contains(current.id) &&
                nodes.contains { $0.id == Host.price && $0.isElement }
        }
        XCTAssertTrue(loading, A11yTree.dump(A11yTree.nodes(host.canvas.root)))
        let current = try XCTUnwrap(host.requests.last)
        XCTAssertNotEqual(first.id, current.id)
        XCTAssertNotEqual(first.query, current.query)
        XCTAssertTrue(current.query.contains("price_min_fen=5000"))
        XCTAssertTrue(current.query.contains("price_max_fen=10000"))
        XCTAssertEqual(WalletStubProtocol.heldIds, [current.id])
        XCTAssertEqual(host.snapshot.conditions, secondConditions)
        XCTAssertEqual(host.snapshot.queryRound, 3)
        assertSpoken(text, count: 1)
        assertFocus(host, focus)

        WalletStubProtocol.release(current.id, with: .envelope(code: 50401, data: "{}", headers: [:]))
        try await host.settle(.error, count: 3)
        let error = try XCTUnwrap(host.snapshot.error)
        XCTAssertEqual(error.code, 50401)
        XCTAssertNotEqual(try XCTUnwrap(host.snapshot.shownSeq), shown)
        XCTAssertEqual(SearchErrorText.text(error, texts: host.page.texts, currentPlatform: host.snapshot.platform),
                       text)
        await waitUntil("不同价格的第二次失败必须重新播报") {
            A11yPostTap.announcements.filter { $0.text == text && !$0.queued }.count >= 2
        }
        assertSpoken(text, count: 2)
        assertFocus(host, focus)
        _ = try priceErrorRetry(host)
    }

    private func expectCompletedRetry(_ host: Host, text: String, previousCount: Int) async throws {
        A11yAudit.finishAnnouncement(text)
        await waitUntil("完成后应直接请求移焦，不等八秒兜底", timeout: 2) {
            host.probes.focused.filter { $0 == self.retryID }.count > previousCount
        }
        await host.canvas.pump()
        assertFocus(host, Array(repeating: retryID, count: previousCount + 1))
        _ = try priceErrorRetry(host)
    }

    private func interruptPriceError(_ text: String) {
        NotificationCenter.default.post(
            name: UIAccessibility.announcementDidFinishNotification, object: nil,
            userInfo: [UIAccessibility.announcementStringValueUserInfoKey: text,
                       UIAccessibility.announcementWasSuccessfulUserInfoKey: false]
        )
    }

    private func priceErrorRetry(_ host: Host) throws -> A11yNode {
        let label = host.page.texts.text(SearchKeys.retry)
        let matches = A11yTree.elements(host.canvas.root).filter { $0.isButton && $0.label == label }
        let retry = try XCTUnwrap(matches.count == 1 ? matches.first : nil)
        XCTAssertFalse(retry.traits.contains(.notEnabled))
        XCTAssertTrue(host.canvas.window.bounds.intersects(retry.frame))
        return retry
    }

    private func retrySecondPrice(_ host: Host, text: String, focus: [String]) async throws {
        assertSpoken(text, count: 2)
        assertFocus(host, focus)
        XCTAssertEqual(host.requests.count, 3)
        XCTAssertEqual(host.snapshot.phase, .error)
        XCTAssertEqual(host.snapshot.conditions, secondConditions)
        XCTAssertEqual(host.snapshot.queryRound, 3)
        let request = try XCTUnwrap(host.requests.last)
        script.on("GET " + Host.path, Host.reply(content: true))
        XCTAssertTrue(A11yTree.activate(try priceErrorRetry(host)))
        try await host.settle(.content, count: 4)
        await host.canvas.pump()
        XCTAssertEqual(host.requests.last?.query, request.query)
        XCTAssertEqual(host.snapshot.conditions, secondConditions)
        XCTAssertEqual(host.snapshot.queryRound, 4)
        assertFocus(host, focus)
    }
}

/// A、B 同文，只回一条中断。用户再手动重试 B 的价格，C 仍报同一个错。
/// 缺失的旧通知使单次成功存在歧义，但旧中断不能取消 C 自己的兜底。
extension SearchPriceOwnershipTests {
    func testThirdPriceErrorAfterOneMissingAndOneInterruptedReplyFocusesOnlyAtItsOwnFallback() async throws {
        let host = try await screen()
        defer { host.close() }
        let (text, released) = try await thirdPriceError(host)
        A11yAudit.finishAnnouncement(text)
        await host.canvas.pump()
        assertFocus(host, [])
        await waitUntil("只有一条同文成功，仍须在第三轮自己的兜底到期后移焦", timeout: 11) {
            host.probes.focused.contains(self.retryID)
        }
        // C 的回包放行前不可能已开始播报。不能借用 A、B 更早开始的八秒计时。
        XCTAssertGreaterThanOrEqual(released.duration(to: ContinuousClock.now), .seconds(8))
        try await verifyThirdPriceResult(host, text: text, focus: [retryID])
    }

    func testThirdPriceErrorInterruptedAgainCannotFocusAtFallbackOrOnALateReply() async throws {
        let host = try await screen()
        defer { host.close() }
        let (text, _) = try await thirdPriceError(host)
        interruptPriceError(text)
        await host.canvas.pump()
        assertFocus(host, [])
        await quietWindow(8.5)
        try await verifyThirdPriceResult(host, text: text, focus: [])
    }

    private func thirdPriceError(_ host: Host) async throws -> (String, ContinuousClock.Instant) {
        let text = try await firstPriceError(host)
        try await secondPriceError(host, text: text)
        let shown = try XCTUnwrap(host.snapshot.shownSeq)
        let previous = try XCTUnwrap(host.requests.last)
        interruptPriceError(text)
        await host.canvas.pump()
        assertSpoken(text, count: 2)
        assertFocus(host, [])

        script.on("GET " + Host.path, .hold)
        XCTAssertTrue(A11yTree.activate(try priceErrorRetry(host)))
        let loading = await host.canvas.wait { _ in
            guard host.requests.count == 4, let current = host.requests.last else { return false }
            return host.snapshot.phase == .loading && WalletStubProtocol.heldIds.contains(current.id)
        }
        XCTAssertTrue(loading, A11yTree.dump(A11yTree.nodes(host.canvas.root)))
        let current = try XCTUnwrap(host.requests.last)
        XCTAssertNotEqual(current.id, previous.id)
        XCTAssertEqual(current.query, previous.query)
        XCTAssertEqual(host.snapshot.conditions, secondConditions)
        XCTAssertEqual(host.snapshot.queryRound, 4)
        XCTAssertEqual(WalletStubProtocol.heldIds, [current.id])
        assertSpoken(text, count: 2)
        assertFocus(host, [])

        let released = ContinuousClock.now
        WalletStubProtocol.release(current.id, with: .envelope(code: 50401, data: "{}", headers: [:]))
        try await host.settle(.error, count: 4)
        let error = try XCTUnwrap(host.snapshot.error)
        XCTAssertEqual(error.code, 50401)
        XCTAssertNotEqual(try XCTUnwrap(host.snapshot.shownSeq), shown)
        XCTAssertEqual(SearchErrorText.text(error, texts: host.page.texts, currentPlatform: host.snapshot.platform),
                       text)
        await waitUntil("主动重试后，同一价格条件的第三次失败也必须真正播报") {
            A11yPostTap.announcements.filter { $0.text == text && !$0.queued }.count >= 3
        }
        assertSpoken(text, count: 3)
        assertFocus(host, [])
        _ = try priceErrorRetry(host)
        return (text, released)
    }

    private func verifyThirdPriceResult(_ host: Host, text: String, focus: [String]) async throws {
        await host.canvas.pump()
        assertFocus(host, focus)
        let shown = try XCTUnwrap(host.snapshot.shownSeq)
        // 旧通知直到兜底过后才到，不能让成功再次移焦，也不能让已被打断的 C 复活。
        A11yAudit.finishAnnouncement(text)
        await host.canvas.pump()
        assertFocus(host, focus)
        assertSpoken(text, count: 3)
        XCTAssertEqual(host.snapshot.shownSeq, shown)
        XCTAssertEqual(host.snapshot.phase, .error)
        XCTAssertEqual(host.snapshot.queryRound, 4)
        XCTAssertEqual(host.snapshot.conditions, secondConditions)
        XCTAssertEqual(host.requests.count, 4)
        let request = try XCTUnwrap(host.requests.last)
        script.on("GET " + Host.path, Host.reply(content: true))
        XCTAssertTrue(A11yTree.activate(try priceErrorRetry(host)))
        try await host.settle(.content, count: 5)
        await host.canvas.pump()
        XCTAssertEqual(host.requests.last?.query, request.query)
        XCTAssertEqual(host.snapshot.conditions, secondConditions)
        XCTAssertEqual(host.snapshot.queryRound, 5)
        assertFocus(host, focus)
    }
}

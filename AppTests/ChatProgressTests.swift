import AgentCore
import UIKit
import XCTest

/// 规划 03 §7.2、§7.5。只验页面的可见进度、真实滚动位置和旧会话隔离，不要求新增接口。
@MainActor
final class ChatProgressTests: XCTestCase {
    override func setUp() async throws {
        try A11yTree.enable(self)
    }

    func testEndWaitsForReturnToBottomAndKeepsReadingPosition() async throws {
        try await checkWhileReading(.end)
    }

    func testFailedWaitsForReturnToBottomAndKeepsReadingPosition() async throws {
        try await checkWhileReading(.failed)
    }

    func testEndFoldsImmediatelyWhenFollowing() async throws {
        try await checkWhileFollowing(.end)
    }

    func testFailedFoldsImmediatelyWhenFollowing() async throws {
        try await checkWhileFollowing(.failed)
    }

    func testNewConversationDropsPendingFoldBeforeAnotherToolStarts() async throws {
        let page = await ChatProgressPage(history: true)
        defer { page.close() }
        try await page.startWhileReading()
        _ = try readingPosition(page)
        try await page.resolve(.end)
        XCTAssertNotNil(page.back)
        try await page.finishAndStartNew()
        assertNoOldContent(page)
        try await checkNextTurn(page)
    }

    func testInvalidatingOldOwnerDropsPendingFoldAndQueuedReply() async throws {
        let old = await ChatProgressPage(history: true)
        defer { old.close() }
        try await old.startWhileReading()
        _ = try readingPosition(old)
        try await old.resolve(.failed)
        XCTAssertNotNil(old.back)
        // AppAgentSession 的身份变化最终调用此入口。此处只测该边界和重建后的页面，不操作账号。
        try old.source.queueBeforeInvalidation()
        old.chat.invalidate()
        try await old.expectCleared()
        assertNoOldContent(old)
        let fresh = await ChatProgressPage(history: false, source: old.source)
        defer { fresh.close() }
        try await fresh.expectCleared()
        assertNoOldContent(fresh)
        try await checkNextTurn(fresh)
        XCTAssertTrue(old.chat.messages.isEmpty, "旧回复不得回填已作废的控制器")
        XCTAssertNil(old.chat.toolStatus)
    }

    private func checkWhileReading(_ phase: ChatProgressStream.Phase) async throws {
        let page = await ChatProgressPage(history: true)
        defer { page.close() }
        try await page.startWhileReading()
        let (timeline, anchor) = try readingPosition(page)
        try await page.resolve(phase)
        XCTAssertNotNil(page.back, page.dump)
        XCTAssertGreaterThan(page.distanceToBottom(timeline), 1)
        let visible = page.visible(in: timeline)
        let current = try XCTUnwrap(visible.first { $0.label == ChatProgressStream.anchor }, page.dump)
        XCTAssertEqual(current.frame.midY, anchor.frame.midY, accuracy: 1, "工具结束不能推移正在读的历史消息")
        // 规格只规定延迟折叠，允许保留原进度或换成该工具的结束文案。
        let expanded = visible.filter { $0.label.contains(ChatProgressStream.first) || $0.label.contains(phase.label) }
        XCTAssertEqual(expanded.count, 1, "回看时 \(phase.rawValue) 进度被过早折叠或重复展示\n\(page.dump)")
        try await page.returnToBottom(timeline)
        let bottom = page.visible(in: timeline)
        XCTAssertTrue(bottom.contains { $0.label.contains(page.hint) }, "回底后生成区仍应位于视口内\n\(page.dump)")
        assertFolded(page)
        XCTAssertEqual(page.source.sessions, ["existing"])
    }

    private func readingPosition(_ page: ChatProgressPage) throws -> (UIScrollView, A11yNode) {
        let scroll = try page.timeline()
        _ = try XCTUnwrap(page.back, "没有进入回看状态\n\(page.dump)")
        XCTAssertGreaterThan(page.distanceToBottom(scroll), 1, "必须真实脱离底部")
        let visible = page.visible(in: scroll)
        let anchor = try XCTUnwrap(visible.first { $0.label == ChatProgressStream.anchor }, page.dump)
        let progress = try XCTUnwrap(visible.first { $0.label.contains(ChatProgressStream.first) },
                                     "第 2 帧必须位于时间线视口内\n\(page.dump)")
        XCTAssertLessThan(anchor.frame.maxY, progress.frame.minY)
        return (scroll, anchor)
    }

    private func checkWhileFollowing(_ phase: ChatProgressStream.Phase) async throws {
        let page = await ChatProgressPage(history: false)
        defer { page.close() }
        try await page.sendAtBottom(ChatProgressStream.first)
        try await page.resolve(phase)
        assertFolded(page)
        XCTAssertEqual(page.source.sessions, ["fresh"])
    }

    private func assertFolded(_ page: ChatProgressPage) {
        XCTAssertNil(page.back)
        XCTAssertTrue(page.chat.sending)
        XCTAssertTrue(page.elements.contains { $0.label.contains(page.hint) }, page.dump)
        XCTAssertFalse(page.elements.contains { node in
            ChatProgressStream.oldLabels.contains { node.label.contains($0) }
        }, "工具结束后，跟随状态不应继续展开进度\n\(page.dump)")
    }

    private func assertNoOldContent(_ page: ChatProgressPage) {
        let old = ChatProgressStream.oldLabels + [
            ChatProgressStream.anchor, "看看京东商品", "旧会话的迟到回复", "已完成本次比较。", ChatProgressStream.marker,
        ]
        XCTAssertFalse(page.elements.contains { node in old.contains { node.label.contains($0) } }, page.dump)
    }

    private func checkNextTurn(_ page: ChatProgressPage) async throws {
        try await page.sendAtBottom(ChatProgressStream.second)
        XCTAssertEqual(page.source.sessions, ["existing", "fresh"])
        assertNoOldContent(page)
        XCTAssertEqual(page.elements.filter { $0.label.contains(ChatProgressStream.second) }.count, 1)
    }
}

extension ChatProgressTests {
    func testNormalReturningDuringQuoteFoldsOnlyTheFinishedProductLookup() async throws {
        try await normalTurn(returnDuringQuote: true)
    }

    func testNormalEndingBothToolsWhileReadingRetainsBothUntilReturn() async throws {
        try await normalTurn(returnDuringQuote: false)
    }

    private func normalTurn(returnDuringQuote: Bool) async throws {
        let page = await ChatProgressPage(history: true, extraHeight: 1200)
        defer { page.close() }
        try await page.startWhileReading()
        let (timeline, anchor) = try readingPosition(page)
        let reply = try XCTUnwrap(page.chat.messages.last?.id)
        try await page.acceptNormal(3...5) {
            page.chat.messages.last?.cards.map(\.id) == ["c1"]
        }
        XCTAssertEqual(page.chat.messages.last?.text, ChatProgressNormal.text)
        XCTAssertEqual(page.chat.messages.last?.cards.first?.products.map(\.id), ["c2", "c3"])
        try checkProgress(page, in: timeline, anchor: anchor, quote: .notStarted)
        try await page.acceptNormal(6...6) {
            page.elements.contains { $0.label.contains(ChatProgressNormal.quoteStart) }
        }
        XCTAssertEqual(page.chat.messages.last?.id, reply)
        try checkProgress(page, in: timeline, anchor: anchor, quote: .active)
        if returnDuringQuote {
            try await page.returnToBottom(timeline)
            XCTAssertNil(page.back)
            assertFirstToolFolded(page)
            let live = page.visible(in: timeline).filter { $0.label.contains(ChatProgressNormal.quoteStart) }
            XCTAssertEqual(live.count, 1, "回底时第二个工具仍在执行，不能随首项一起折叠\n\(page.dump)")
        }
        // 用同一条流后续的第 9 帧证明第 7 帧已消费。暂缓 done，区分工具折叠与整轮结束。
        try await page.acceptNormal(7...9) {
            page.chat.suggestions.map(\.title) == ["换一批", "再便宜点", "只看京东"]
        }
        XCTAssertEqual(page.chat.messages.last?.id, reply)
        XCTAssertEqual(page.chat.messages.last?.cards.map(\.id), ["c1", "c4"])
        XCTAssertEqual(page.chat.messages.last?.cards.last?.products.map(\.id), ["c5"])
        if !returnDuringQuote {
            try checkProgress(page, in: timeline, anchor: anchor, quote: .ended)
            try await page.returnToBottom(timeline)
        }
        assertFolded(page)
        XCTAssertFalse(page.elements.contains { node in
            node.label.contains(ChatProgressNormal.quoteStart) || node.label.contains(ChatProgressNormal.quoteEnd)
        }, "回底且第二项结束后不得继续展开第二段进度\n\(page.dump)")
        XCTAssertEqual(page.source.sessions, ["existing"])
    }

    private enum QuoteStage { case notStarted, active, ended }

    private func checkProgress(_ page: ChatProgressPage, in timeline: UIScrollView,
                               anchor: A11yNode, quote: QuoteStage) throws {
        XCTAssertNotNil(page.back, page.dump)
        XCTAssertGreaterThan(page.distanceToBottom(timeline), 1)
        let visible = page.visible(in: timeline)
        let current = try XCTUnwrap(visible.first { $0.label == ChatProgressStream.anchor }, page.dump)
        XCTAssertEqual(current.frame.midY, anchor.frame.midY, accuracy: 1, "同轮工具切换不能推移阅读位置")
        let first = visible.filter {
            $0.label.contains(ChatProgressStream.first) || $0.label.contains(ChatProgressStream.Phase.end.label)
        }
        XCTAssertEqual(first.count, 1, "回看中已结束的商品查询提前消失或重复出现，阶段 \(quote)\n\(page.dump)")
        let active = visible.filter { $0.label.contains(ChatProgressNormal.quoteStart) }
        let ended = visible.filter { $0.label.contains(ChatProgressNormal.quoteEnd) }
        switch quote {
        case .notStarted:
            XCTAssertTrue(active.isEmpty && ended.isEmpty)
        case .active:
            XCTAssertEqual(active.count, 1, page.dump)
            XCTAssertTrue(ended.isEmpty)
        case .ended:
            XCTAssertEqual(active.count + ended.count, 1, "回看时第二个工具也应延迟折叠\n\(page.dump)")
        }
    }

    private func assertFirstToolFolded(_ page: ChatProgressPage) {
        XCTAssertFalse(page.elements.contains { node in
            node.label.contains(ChatProgressStream.first) || node.label.contains(ChatProgressStream.Phase.end.label)
        }, "回底后首段商品查询应已折叠\n\(page.dump)")
    }
}

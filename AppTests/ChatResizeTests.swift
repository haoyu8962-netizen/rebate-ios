import AgentCore
import DesignSystem
import UIKit
import XCTest

/// 03 §7.2 / §7.5。增高同一真实窗口，实测整段内容稳定地进入视口后再查跟随。
/// 不以单次布局、busy 引起的反馈行变化、按钮自身是否存在作为物理回底的证据。
@MainActor
final class ChatResizeTests: XCTestCase {
    override func setUp() async throws {
        try A11yTree.enable(self)
    }

    func testWindowFitsDuringActiveToolThenEndFoldsAndNextMessageFollows() async throws {
        let page = await ChatProgressPage(history: true)
        defer { page.close() }
        let original = try await reading(page)
        try await growToFit(page, from: original)
        XCTAssertTrue(page.elements.contains { $0.label.contains(ChatProgressStream.first) },
                      "仅改变视口不能把仍执行中的工具折叠")
        try await page.resolve(.end)
        try await verifyFoldAndNextMessage(page)
    }

    func testAlreadyDeferredFailureFoldsWhenWindowFitsAndNextMessageFollows() async throws {
        let page = await ChatProgressPage(history: true)
        defer { page.close() }
        let original = try await reading(page)
        try await page.resolve(.failed)
        let pending = try confirmReading(page, phase: .failed)
        XCTAssertEqual(pending.viewport.height, original.viewport.height, accuracy: 1)
        try await growToFit(page, from: pending)
        try await verifyFoldAndNextMessage(page)
    }

    func testPartialGrowthStillLeavesTheEndOffscreenAndKeepsReading() async throws {
        let page = await ChatProgressPage(history: true)
        defer { page.close() }
        let original = try await reading(page)
        let anchor = try XCTUnwrap(page.elements.first { $0.label == ChatProgressStream.anchor })
        grow(page, by: original.remaining / 2)
        let changed = try await stableSize(page, after: original) { $0.remaining > 1 }
        XCTAssertGreaterThan(changed.viewport.height, original.viewport.height)
        XCTAssertGreaterThan(changed.content.height, changed.viewport.height)
        try await page.resolve(.end)
        let pending = try confirmReading(page, phase: .end)
        let current = try XCTUnwrap(page.elements.first { $0.label == ChatProgressStream.anchor })
        XCTAssertEqual(current.frame.midY - pending.viewport.minY, anchor.frame.midY - original.viewport.minY,
                       accuracy: 1, "没有读到末尾就不能把用户推到底部")
        let list = try page.timeline()
        try await page.returnToBottom(list)
        XCTAssertNil(page.chat.readingOffset)
        XCTAssertTrue(page.elements.contains { $0.label.contains(page.hint) })
    }

    private func reading(_ page: ChatProgressPage) async throws -> Measurement {
        try await page.startWhileReading()
        return try confirmReading(page, phase: nil)
    }

    private func confirmReading(_ page: ChatProgressPage, phase: ChatProgressStream.Phase?) throws -> Measurement {
        let list = try page.timeline()
        let metric = measure(list, in: page.resizeCanvas.window)
        XCTAssertGreaterThan(metric.remaining, 1, page.dump)
        XCTAssertNotNil(page.back, page.dump)
        _ = try XCTUnwrap(page.chat.readingOffset, "须先有实际记录的阅读位置，不由测试赋值")
        XCTAssertTrue(page.chat.sending && page.chat.busy)
        let shown = page.visible(in: list)
        XCTAssertTrue(shown.contains { $0.label == ChatProgressStream.anchor }, page.dump)
        let labels = [ChatProgressStream.first, phase?.label].compactMap(\.self)
        XCTAssertEqual(shown.filter { node in labels.contains { node.label.contains($0) } }.count, 1, page.dump)
        return metric
    }

    private func growToFit(_ page: ChatProgressPage, from original: Measurement) async throws {
        let sample = try XCTUnwrap(page.elements.first { $0.label == ChatProgressStream.anchor })
        let overflow = original.content.height - original.viewport.height
        XCTAssertGreaterThan(overflow, 0)
        XCTAssertGreaterThan(sample.frame.height, 0)
        // 按实际缺口再留一行余量。下一轮仍须通过实际测量证明内容再次超出视口。
        grow(page, by: overflow + sample.frame.height)
        let changed = try await stableSize(page, after: original) { measurement in
            measurement.fits && self.endpointsVisible(page, in: measurement.viewport)
        }
        XCTAssertGreaterThan(changed.viewport.height, changed.content.height)
        XCTAssertTrue(changed.fits)
        XCTAssertTrue(endpointsVisible(page, in: changed.viewport), page.dump)
        XCTAssertTrue(page.chat.sending && page.chat.busy)
        XCTAssertEqual(page.source.sessions, ["existing"])
        XCTAssertNil(page.back, "整段已完整可见，不应再要求点回到底部\n\(page.dump)")
        XCTAssertNil(page.chat.readingOffset, "读到末尾后不能继续保存旧回看位置")
    }

    private func verifyFoldAndNextMessage(_ page: ChatProgressPage) async throws {
        XCTAssertTrue(page.chat.sending && page.chat.busy)
        XCTAssertTrue(page.elements.contains { $0.label.contains(page.hint) }, page.dump)
        XCTAssertFalse(page.elements.contains { node in
            ChatProgressStream.oldLabels.contains { node.label.contains($0) }
        }, "已结束工具应折叠\n\(page.dump)")
        XCTAssertNil(page.back)
        XCTAssertNil(page.chat.readingOffset)
        let prior = try XCTUnwrap(page.chat.messages.last?.id)
        let count = page.chat.messages.count
        try page.source.finish()
        try await page.wait("第一轮已完成") {
            !page.chat.busy && page.chat.messages.last?.text == "已完成本次比较。"
        }
        // 不点会主动切回跟随模式的发送按钮。由同一控制器的公开入口送达下一轮。
        let question = "下一轮本机问题"
        let chat = page.chat
        let next = Task { await chat.submit(question) }
        defer { next.cancel() }
        try await page.wait("第二轮已到且消息再次实际超出视口") {
            guard chat.messages.count == count + 2, chat.sending, chat.canStop,
                  let value = self.currentSize(page) else { return false }
            return value.content.height > value.viewport.height + CouliSpacing.s4 + 1
        }
        await page.resizeCanvas.pump()
        let list = try page.timeline()
        let value = measure(list, in: page.resizeCanvas.window)
        XCTAssertGreaterThan(value.content.height - value.viewport.height, CouliSpacing.s4 + 1)
        XCTAssertGreaterThan(list.contentOffset.y + list.adjustedContentInset.top, 0, "必须真的滚过")
        XCTAssertLessThanOrEqual(value.remaining, 1, "新增消息后应跟随至时间线末尾\n\(page.dump)")
        XCTAssertNil(page.chat.readingOffset)
        XCTAssertNil(page.back)
        XCTAssertEqual(page.source.sessions, ["existing", "existing"])
        XCTAssertNotEqual(chat.messages.last?.id, prior)
        XCTAssertEqual(chat.messages.dropLast().last?.text, question)
        XCTAssertNil(chat.problem)
        let visible = page.visible(in: list)
        XCTAssertTrue(visible.contains { $0.label == question }, page.dump)
        XCTAssertTrue(visible.contains { $0.label.contains(ChatProgressStream.second) }, page.dump)
    }
}

extension ChatResizeTests {
    private struct Measurement: Equatable {
        let viewport: CGRect
        let content: CGRect

        var remaining: CGFloat {
            content.maxY - CouliSpacing.s4 - viewport.maxY
        }

        var fits: Bool {
            content.height > 0 && viewport.height > content.height &&
                content.minY >= viewport.minY - 1 && content.maxY <= viewport.maxY + 1
        }
    }

    private func measure(_ list: UIScrollView, in window: UIWindow) -> Measurement {
        let usable = list.bounds.inset(by: list.adjustedContentInset)
        let bounds = UIAccessibility.convertToScreenCoordinates(window.bounds, in: window)
        let area = UIAccessibility.convertToScreenCoordinates(usable, in: list).intersection(bounds)
        let content = CGRect(origin: .zero, size: list.contentSize)
        return Measurement(viewport: area, content: UIAccessibility.convertToScreenCoordinates(content, in: list))
    }

    /// 视口足够高时，V3 的 timeline() 会按设计排除无需滚动的列表。此处也测量不溢出的同一窗口。
    private func currentSize(_ page: ChatProgressPage) -> Measurement? {
        let window = page.resizeCanvas.window
        func collect(_ view: UIView) -> [UIScrollView] {
            guard !view.isHidden, view.alpha > 0 else { return [] }
            var lists = view.subviews.flatMap { collect($0) }
            if let scroll = view as? UIScrollView, !(scroll is UITextView), scroll.window === window {
                lists.append(scroll)
            }
            return lists
        }
        guard let scroll = collect(window).max(by: { $0.bounds.height < $1.bounds.height }) else { return nil }
        return measure(scroll, in: window)
    }

    private func endpointsVisible(_ page: ChatProgressPage, in viewport: CGRect) -> Bool {
        let elements = page.elements
        return ["看看杯子", "本机商品样例"].allSatisfy { text in
            elements.contains { $0.label == text && !$0.frame.isEmpty && viewport.contains($0.frame) }
        }
    }

    private func grow(_ page: ChatProgressPage, by amount: CGFloat) {
        let window = page.resizeCanvas.window
        var target = window.frame
        target.size.height += amount.rounded(.up)
        window.frame = target
        window.rootViewController?.view.frame = window.bounds
        window.rootViewController?.view.setNeedsLayout()
        window.layoutIfNeeded()
    }

    private func stableSize(_ page: ChatProgressPage, after original: Measurement,
                            where matches: (Measurement) -> Bool) async throws -> Measurement {
        var previous: Measurement?
        try await page.wait("窗口已增高并连续测到符合条件的相同视口与内容尺寸") {
            let current = self.currentSize(page)
            defer { previous = current }
            guard let current, previous == current, current.viewport.height > original.viewport.height else {
                return false
            }
            return matches(current)
        }
        await page.resizeCanvas.pump()
        let final = try XCTUnwrap(currentSize(page), page.dump)
        XCTAssertGreaterThan(final.viewport.height, original.viewport.height)
        XCTAssertTrue(matches(final), "布局稳定后实测结果不符 \(final)\n\(page.dump)")
        return final
    }
}

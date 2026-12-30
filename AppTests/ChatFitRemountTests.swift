import Agent
@testable import AgentCore
@testable import Couli
import DesignSystem
import SwiftUI
import UIKit
import XCTest

/// 03 §7.2、§7.5。小窗口回看中的工具已经结束。离开后，首次重挂就能看到完整历史。
/// 沿用 V3 的真实回看入口和分帧服务。两个画布均不改尺寸，也不向控制器写入滚动状态。
@MainActor
final class ChatFitRemountTests: XCTestCase {
    func testDeferredEndFoldsOnFirstLargeRemountThenOverflowFollows() async throws {
        try A11yTree.enable(self)
        let page = await ChatProgressPage(history: true)
        defer { page.close() }
        let old = page.resizeCanvas
        let chat = page.chat
        let original = try await leavePendingEnd(page)
        let sample = try XCTUnwrap(page.elements.first { $0.label == ChatProgressStream.anchor })
        let extra = original.content.height - original.viewport.height
        XCTAssertGreaterThan(extra, 0)
        XCTAssertGreaterThan(sample.frame.height, 0)
        let size = CGSize(width: old.window.bounds.width,
                          height: old.window.bounds.height + (extra + sample.frame.height).rounded(.up))
        let ids = chat.messages.map(\.id)
        let texts = chat.messages.map(\.text)
        let generation = chat.readingGeneration
        attach(report(old), stage: "小窗口离底且工具已结束")
        // 仅卸载视图。page.close() 同时作废会话，留到测试最终清理时调用。
        old.close()
        await old.pump()
        XCTAssertTrue(old.window.isHidden)
        XCTAssertNil(old.window.rootViewController)
        _ = try XCTUnwrap(chat.readingOffset, "旧窗口离开后应保存实际回看位置")
        XCTAssertTrue(chat.sending && chat.busy)
        let fresh = mount(chat, size: size)
        defer { fresh.close() }
        XCTAssertFalse(fresh.window === old.window)
        let fitted = try await verifyInitialFit(fresh, original: original)
        XCTAssertEqual(fresh.window.bounds.size, size)
        XCTAssertEqual(chat.readingGeneration, generation)
        XCTAssertEqual(chat.messages.map(\.id), ids)
        XCTAssertEqual(chat.messages.map(\.text), texts)
        XCTAssertEqual(chat.suggestions.map(\.title), [ChatProgressStream.marker])
        XCTAssertEqual(page.source.olderPages, 1)
        XCTAssertEqual(page.source.sessions, ["existing"])
        assertFolded(page, canvas: fresh, fitted: fitted)
        try await verifyFollow(page, canvas: fresh)
        XCTAssertEqual(fresh.window.bounds.size, size)
    }

    private func leavePendingEnd(_ page: ChatProgressPage) async throws -> Geometry {
        try await page.startWhileReading()
        let list = try page.timeline()
        let first = try XCTUnwrap(page.visible(in: list).first { $0.label == ChatProgressStream.anchor }, page.dump)
        XCTAssertGreaterThan(page.distanceToBottom(list), 1, page.dump)
        XCTAssertTrue(page.visible(in: list).contains { $0.label.contains(ChatProgressStream.first) }, page.dump)
        try await page.resolve(.end)
        let current = try page.timeline()
        let reading = measure(current, in: page.resizeCanvas.window)
        let visible = page.visible(in: current)
        let anchor = try XCTUnwrap(visible.first { $0.label == ChatProgressStream.anchor }, page.dump)
        XCTAssertEqual(anchor.frame.midY, first.frame.midY, accuracy: 1, page.dump)
        let expanded = visible.filter {
            $0.label.contains(ChatProgressStream.first) || $0.label.contains(ChatProgressStream.Phase.end.label)
        }
        _ = try XCTUnwrap(expanded.count == 1 ? expanded.first : nil, "结束工具仍须在回看区展示一次\n\(page.dump)")
        _ = try XCTUnwrap(page.back, page.dump)
        _ = try XCTUnwrap(page.chat.readingOffset, page.dump)
        _ = try XCTUnwrap(reading.remaining > 1 ? true : nil, "小窗口必须真实离底\n\(page.dump)")
        XCTAssertEqual(page.chat.messages.count, 6)
        XCTAssertTrue(page.chat.sending && page.chat.busy)
        return reading
    }

    private func mount(_ chat: AgentChatController, size: CGSize) -> A11yCanvas {
        // 同 ChatProgressPage(history: true) 的样例与入口，保持内容和字号不变。
        let sample = AnyView(Text(verbatim: "本机商品样例").frame(height: 352))
        let actions = AgentActions(
            text: { AgentDraftTexts.feedback[$0] ?? AgentDraftTexts.page[$0] ?? AppSearchTexts().text($0) },
            search: { _ in XCTFail("意外搜索") }, quota: { _ in XCTFail("意外额度动作") },
            open: { _ in XCTFail("意外跳转") }, buy: { _ in XCTFail("意外购买") },
            prepare: { _, data in data }, consent: [:], pasteResult: sample
        )
        return A11yCanvas(AnyView(AgentScreen(chat: chat, actions: actions)), width: size.width, height: size.height)
    }

    private func verifyInitialFit(_ canvas: A11yCanvas, original: Geometry) async throws -> Geometry {
        // 先独立证明包括未折叠工具在内的旧内容也能放下，不能以按钮消失或行高缩短倒推出余量。
        let fitted = try await stable(canvas, stage: "新窗口首次挂载") { measurement, elements in
            measurement.fits && measurement.viewport.height > original.content.height
                && self.endpoints(elements, in: measurement.viewport)
        }
        XCTAssertGreaterThan(fitted.viewport.height, original.content.height)
        XCTAssertGreaterThan(fitted.viewport.height, fitted.content.height)
        XCTAssertGreaterThan(fitted.viewport.height, original.viewport.height)
        XCTAssertEqual(fitted.viewport.width, original.viewport.width, accuracy: 1)
        XCTAssertTrue(fitted.fits)
        XCTAssertTrue(endpoints(A11yTree.elements(canvas.root), in: fitted.viewport))
        return fitted
    }

    private func assertFolded(_ page: ChatProgressPage, canvas: A11yCanvas, fitted: Geometry) {
        let elements = A11yTree.elements(canvas.root)
        let details = report(canvas)
        XCTAssertTrue(page.chat.sending && page.chat.busy, details)
        XCTAssertNil(page.chat.problem)
        XCTAssertNil(page.chat.readingOffset, details)
        XCTAssertFalse(hasReturn(elements), details)
        XCTAssertFalse(elements.contains { node in
            ChatProgressStream.oldLabels.contains { node.label.contains($0) }
        }, "首次挂载已有足够空间，已结束的工具应折叠\n\(details)")
        XCTAssertTrue(elements.contains {
            $0.label.contains(page.hint) && !$0.frame.isEmpty && fitted.viewport.contains($0.frame)
        }, details)
    }

    private func verifyFollow(_ page: ChatProgressPage, canvas: A11yCanvas) async throws {
        let chat = page.chat
        let prior = try XCTUnwrap(chat.messages.last?.id)
        let count = chat.messages.count
        try page.source.finish()
        let finished = await canvas.wait { _ in
            !chat.busy && chat.messages.last?.text == "已完成本次比较。"
        }
        _ = try XCTUnwrap(finished ? true : nil, report(canvas))
        // 继续用同一控制器，避免发送按钮主动切回跟随状态。
        let question = "下一轮本机问题"
        let next = Task { await chat.submit(question) }
        defer { next.cancel() }
        let final = try await stable(canvas, stage: "下一轮实际溢出") { value, elements in
            chat.messages.count == count + 2 && chat.canStop && chat.sending
                && value.content.height > value.viewport.height + CouliSpacing.s4 + 1
                && elements.contains { $0.label.contains(ChatProgressStream.second) }
        }
        let details = report(canvas)
        let list = try XCTUnwrap(timeline(canvas), details)
        XCTAssertGreaterThan(list.contentOffset.y + list.adjustedContentInset.top, 0, details)
        XCTAssertGreaterThan(final.content.height - final.viewport.height, CouliSpacing.s4 + 1, details)
        XCTAssertGreaterThan(final.viewport.minY - final.content.minY, 0, "实际滚动后才可到达末尾\n\(details)")
        XCTAssertLessThanOrEqual(final.remaining, 1, details)
        XCTAssertNil(chat.readingOffset, details)
        let elements = A11yTree.elements(canvas.root)
        XCTAssertFalse(hasReturn(elements), details)
        XCTAssertEqual(page.source.sessions, ["existing", "existing"])
        XCTAssertEqual(page.source.olderPages, 1)
        XCTAssertNotEqual(chat.messages.last?.id, prior)
        XCTAssertEqual(chat.messages.dropLast().last?.text, question)
        XCTAssertNil(chat.problem)
        let visible = elements.filter {
            !$0.frame.isEmpty && final.viewport.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }
        XCTAssertTrue(visible.contains { $0.label == question }, details)
        XCTAssertTrue(visible.contains { $0.label.contains(ChatProgressStream.second) }, details)
    }
}

extension ChatFitRemountTests {
    private struct Geometry: Equatable {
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

    private func measure(_ list: UIScrollView, in window: UIWindow) -> Geometry {
        let usable = list.bounds.inset(by: list.adjustedContentInset)
        let host = UIAccessibility.convertToScreenCoordinates(window.bounds, in: window)
        let area = UIAccessibility.convertToScreenCoordinates(usable, in: list).intersection(host)
        let content = CGRect(origin: .zero, size: list.contentSize)
        return Geometry(viewport: area, content: UIAccessibility.convertToScreenCoordinates(content, in: list))
    }

    private func timeline(_ canvas: A11yCanvas) -> UIScrollView? {
        let window = canvas.window
        let scrolls = BindPhoneLayoutCanvas.all(window).compactMap { $0 as? UIScrollView }
        let candidates = scrolls.filter {
            !($0 is UITextView) && $0.window === window && !$0.isHidden && $0.alpha > 0
        }
        return candidates.max(by: { $0.bounds.height < $1.bounds.height })
    }

    private func current(_ canvas: A11yCanvas) -> Geometry? {
        timeline(canvas).map { measure($0, in: canvas.window) }
    }

    private func endpoints(_ elements: [A11yNode], in viewport: CGRect) -> Bool {
        ["看看杯子", ChatProgressStream.anchor, "看看京东商品", "本机商品样例"].allSatisfy { text in
            elements.contains { $0.label == text && !$0.frame.isEmpty && viewport.contains($0.frame) }
        }
    }

    private func hasReturn(_ elements: [A11yNode]) -> Bool {
        elements.contains { $0.isButton && $0.label.contains("回到底部") }
    }

    private func stable(_ canvas: A11yCanvas, stage: String,
                        matches: (Geometry, [A11yNode]) -> Bool) async throws -> Geometry {
        var previous: Geometry?
        let ready = await canvas.wait { nodes in
            let value = self.current(canvas)
            defer { previous = value }
            guard let value, value == previous else { return false }
            return matches(value, nodes.filter(\.isElement))
        }
        await canvas.pump()
        let details = report(canvas)
        attach(details, stage: stage)
        let final = try XCTUnwrap(ready ? current(canvas) : nil, "\(stage)\n\(details)")
        _ = try XCTUnwrap(matches(final, A11yTree.elements(canvas.root)) ? true : nil, "\(stage)\n\(details)")
        return final
    }

    private func attach(_ details: String, stage: String) {
        XCTContext.runActivity(named: stage) { activity in
            let proof = XCTAttachment(string: details)
            proof.lifetime = .keepAlways
            activity.add(proof)
        }
    }

    private func report(_ canvas: A11yCanvas) -> String {
        let elements = A11yTree.elements(canvas.root)
        let frames = elements.map { "\($0.description) frame=\($0.frame)" }
        return (["window=\(canvas.window.bounds) geometry=\(String(describing: current(canvas)))"] + frames)
            .joined(separator: "\n")
    }
}

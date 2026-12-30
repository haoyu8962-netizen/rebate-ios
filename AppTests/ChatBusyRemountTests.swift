import Agent
@testable import AgentCore
@testable import Couli
import CouliNetwork
import DesignSystem
import SwiftUI
import UIKit
import XCTest

/// 只在 V3 的内存服务与真实控制器之间暂存首帧。等待期间不改变窗口或滚动位置。
@MainActor
private final class ChatRemountBeforeMeta: AgentServing {
    let source = ChatProgressStream(history: true)
    private var buffered: AsyncStream<AgentDelivery>?
    private var output: AsyncStream<AgentDelivery>.Continuation?
    private var forwarding: Task<Void, Never>?

    var waiting: Bool {
        buffered != nil
    }

    func request(_ call: ApiCall) async -> ApiResult {
        await source.request(call)
    }

    func replies(session: String, body: String) -> AsyncStream<AgentDelivery> {
        buffered = source.replies(session: session, body: body)
        let pair = AsyncStream.makeStream(of: AgentDelivery.self)
        output = pair.continuation
        return pair.stream
    }

    func release() throws {
        let messages = try XCTUnwrap(buffered)
        let target = try XCTUnwrap(output)
        buffered = nil
        forwarding = Task {
            for await message in messages {
                target.yield(message)
            }
            target.finish()
        }
    }

    func cancelReply() {
        forwarding?.cancel()
        forwarding = nil
        source.cancelReply()
        buffered = nil
        output?.finish()
        output = nil
    }
}

/// 同一窗口大小，同一回合。只在等待 meta 时两次实测整段内容都能放下，再放行真实分帧。
/// 对照 ChatFitRemountTests 的永久增高场景。这里只改变宿主，不改变会话、草稿或回看位置。
@MainActor
final class ChatBusyRemountTests: XCTestCase {
    private struct Bounds: Equatable {
        let viewport: CGRect
        let content: CGRect

        var remaining: CGFloat {
            content.maxY - CouliSpacing.s4 - viewport.maxY
        }

        var fits: Bool {
            content.height > 0 && content.height < viewport.height &&
                content.minY >= viewport.minY - 1 && content.maxY <= viewport.maxY + 1
        }
    }

    private struct Reading {
        let bounds: Bounds
        let anchor: CGFloat
    }

    func testTransientFitBeforeMetaKeepsReadingAcrossSameSizeRemountAndReply() async throws {
        try A11yTree.enable(self)
        let service = ChatRemountBeforeMeta()
        let config = AgentAvailability(config: """
        {"agent":{"enabled":true},"features":{"flags":{"agent.entry.visible":true}},
        "legal":{"ai_third_party":{"version":1}}}
        """)
        let chat = AgentChatController(remote: service, availability: config)
        await chat.open()
        let canvas = mount(chat)
        defer {
            chat.invalidate()
            canvas.close()
        }
        let list = try await prepareReading(chat, canvas: canvas)
        let original = measure(list)
        let anchor = try visibleFirstQuestion(canvas, in: original.viewport, list: list, phase: "发送前")
        let ready = service.source.sessions.isEmpty && service.source.olderPages == 1
            && !chat.busy && chat.messages.count == 4 && chat.readingOffset != nil
            && original.remaining > 1 && list.window === canvas.window && visibleReturn(canvas)
        _ = try XCTUnwrap(ready ? true : nil, diagnostic("锁定发送前", canvas, list))
        let size = canvas.window.bounds.size
        let reading = Reading(bounds: original, anchor: anchor)
        let ids = chat.messages.map(\.id)
        let generation = chat.readingGeneration
        attach("发送前", chat: chat, canvas: canvas, list: list)
        let turn = Task { await chat.submit("看看京东商品") }
        defer { turn.cancel() }
        let interim = try await confirmHeld(canvas, chat, service, original: original, phase: "旧窗等待首帧")
        canvas.close()
        await canvas.pump()
        XCTAssertTrue(canvas.window.isHidden)
        XCTAssertNil(canvas.window.rootViewController)
        XCTAssertTrue(service.waiting && chat.busy)
        let rebuilt = mount(chat, size: size)
        defer { rebuilt.close() }
        XCTAssertFalse(rebuilt.window === canvas.window)
        let again = try await confirmHeld(rebuilt, chat, service, original: original, phase: "新窗等待首帧")
        XCTAssertEqual(rebuilt.window.bounds.size, size)
        XCTAssertEqual(again.content.height, interim.content.height, accuracy: 1)
        XCTAssertEqual(chat.messages.map(\.id), ids)
        XCTAssertEqual(chat.readingGeneration, generation)
        try await resumeReply(rebuilt, chat, service, reading: reading)
        XCTAssertEqual(chat.messages.prefix(ids.count).map(\.id), ids)
        XCTAssertEqual(chat.readingGeneration, generation)
        XCTAssertEqual(rebuilt.window.bounds.size, size)
        XCTAssertEqual(service.source.sessions, ["existing"])
        XCTAssertEqual(service.source.olderPages, 1)
        XCTAssertNil(chat.problem)
    }

    /// 只判定临时容纳和同一轮请求仍挂起。反馈行、按钮和此时的阅读位置只留证。
    private func confirmHeld(_ canvas: A11yCanvas, _ chat: AgentChatController, _ service: ChatRemountBeforeMeta,
                             original: Bounds, phase: String) async throws -> Bounds {
        await canvas.pump()
        let list = try timeline(canvas)
        var previous: Bounds?
        let settled = await canvas.wait { nodes in
            let value = self.measure(list)
            defer { previous = value }
            return service.waiting && chat.busy && chat.messages.count == 4 && previous == value &&
                value.fits && self.fullyVisible(nodes, in: value.viewport)
        }
        await canvas.pump()
        attach(phase, chat: chat, canvas: canvas, list: list)
        let value = measure(list)
        let elements = A11yTree.elements(canvas.root)
        let ready = settled && list.window === canvas.window && value.fits
            && fullyVisible(elements, in: value.viewport) && service.waiting && chat.busy && chat.messages.count == 4
        _ = try XCTUnwrap(ready ? true : nil, diagnostic(phase, canvas, list))
        assertSameViewport(value, original)
        XCTAssertGreaterThan(original.content.height, value.viewport.height)
        XCTAssertLessThan(value.content.height, value.viewport.height)
        XCTAssertFalse(elements.contains { $0.label.contains(ChatProgressStream.first) })
        XCTAssertEqual(service.source.sessions, ["existing"])
        XCTAssertEqual(service.source.olderPages, 1)
        return value
    }

    private func fullyVisible(_ nodes: [A11yNode], in viewport: CGRect) -> Bool {
        ["看看杯子", ChatProgressStream.anchor, "本机商品样例"].allSatisfy { label in
            nodes.contains { $0.isElement && $0.label == label && !$0.frame.isEmpty && viewport.contains($0.frame) }
        }
    }

    private func resumeReply(_ canvas: A11yCanvas, _ chat: AgentChatController,
                             _ service: ChatRemountBeforeMeta, reading: Reading) async throws {
        try service.release()
        let started = await canvas.wait { nodes in
            chat.canStop && chat.messages.count == 6 && nodes.contains { $0.label.contains(ChatProgressStream.first) }
        }
        _ = try XCTUnwrap(started ? true : nil, A11yTree.dump(A11yTree.elements(canvas.root)))
        try await assertStillReading(canvas, chat, reading: reading, phase: "新窗已收到首帧及工具进度")
        try service.source.resolve(.end)
        let ended = await canvas.wait { _ in chat.suggestions.map(\.title) == [ChatProgressStream.marker] }
        _ = try XCTUnwrap(ended ? true : nil, A11yTree.dump(A11yTree.elements(canvas.root)))
        try service.source.finish()
        let finished = await canvas.wait { _ in
            !chat.busy && chat.messages.count == 6 && chat.messages.last?.text == "已完成本次比较。"
        }
        _ = try XCTUnwrap(finished ? true : nil, A11yTree.dump(A11yTree.elements(canvas.root)))
        try await assertStillReading(canvas, chat, reading: reading, phase: "新窗已收到完整回复")
    }

    private func assertStillReading(_ canvas: A11yCanvas, _ chat: AgentChatController,
                                    reading: Reading, phase: String) async throws {
        await canvas.pump()
        let list = try timeline(canvas)
        let value = measure(list)
        let details = diagnostic(phase, canvas, list)
        attach(phase, chat: chat, canvas: canvas, list: list)
        if chat.busy {
            assertSameViewport(value, reading.bounds)
        } else {
            // 回复结束可展示建议。外窗保持同尺寸，按此时的真实可见范围查离底与首题位置。
            XCTAssertEqual(value.viewport.width, reading.bounds.viewport.width, accuracy: 1)
        }
        XCTAssertGreaterThan(value.content.height, value.viewport.height, details)
        XCTAssertGreaterThan(value.remaining, 1, "短暂容纳不能让用户丢失回看位置\n\(details)")
        XCTAssertNotNil(chat.readingOffset, details)
        XCTAssertTrue(visibleReturn(canvas), details)
        // 首帧若已丢失位置仍保留失败，并继续收集完整回复后的独立证据。
        let first = A11yTree.elements(canvas.root).first {
            $0.label == "看看杯子" && !$0.frame.isEmpty && value.viewport.contains($0.frame)
        }
        XCTAssertNotNil(first, details)
        if let first {
            XCTAssertEqual(first.frame.midY - value.viewport.minY, reading.anchor, accuracy: 1, details)
        }
    }

    private func assertSameViewport(_ value: Bounds, _ original: Bounds) {
        XCTAssertEqual(value.viewport.width, original.viewport.width, accuracy: 1)
        XCTAssertEqual(value.viewport.height, original.viewport.height, accuracy: 1)
    }

    private func attach(_ phase: String, chat: AgentChatController, canvas: A11yCanvas, list: UIScrollView) {
        let feedback = A11yTree.elements(canvas.root).filter { $0.isButton && $0.label == "有帮助" }.count
        let details = diagnostic(phase, canvas, list)
        let note = "window=\(canvas.window.bounds) reading=\(String(describing: chat.readingOffset)) "
            + "feedback=\(feedback) busy=\(chat.busy) messages=\(chat.messages.count) fits=\(measure(list).fits)"
        XCTContext.runActivity(named: phase) { activity in
            let proof = XCTAttachment(string: note + "\n" + details)
            proof.lifetime = .keepAlways
            activity.add(proof)
        }
    }
}

extension ChatBusyRemountTests {
    private func mount(_ chat: AgentChatController, size: CGSize? = nil) -> A11yCanvas {
        let actions = AgentActions(
            text: { AgentDraftTexts.feedback[$0] ?? AgentDraftTexts.page[$0] ?? AppSearchTexts().text($0) },
            search: { _ in XCTFail("意外搜索") }, quota: { _ in XCTFail("意外额度动作") },
            open: { _ in XCTFail("意外跳转") }, buy: { _ in XCTFail("意外购买") },
            prepare: { _, data in data }, consent: [:],
            pasteResult: AnyView(Text(verbatim: "本机商品样例").frame(height: 352))
        )
        let page = AnyView(AgentScreen(chat: chat, actions: actions))
        guard let size else { return A11yCanvas(page) }
        return A11yCanvas(page, width: size.width, height: size.height)
    }

    private func prepareReading(_ chat: AgentChatController, canvas: A11yCanvas) async throws -> UIScrollView {
        await canvas.pump()
        let initial = try timeline(canvas)
        let earlier = try await positionBeforeSending(canvas, list: initial, phase: "点更早前", earlier: true)
        XCTAssertTrue(A11yTree.activate(earlier))
        let reading = await canvas.wait { _ in chat.messages.count == 4 && !chat.busy && self.hasReturn(canvas) }
        XCTAssertTrue(reading, A11yTree.dump(A11yTree.elements(canvas.root)))
        await canvas.pump()
        let list = try timeline(canvas)
        _ = try await positionBeforeSending(canvas, list: list, phase: "历史加载后", earlier: false)
        let previous = measure(list)
        let row = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.isButton && $0.label == "有帮助" })
        // 只在请求前校准：让闲置内容超出约半行反馈加末尾留白。请求中绝不再调窗口。
        let extra = previous.remaining - row.frame.height / 2
        XCTAssertGreaterThan(extra, 0)
        let window = canvas.window
        var target = window.frame
        target.size.height += extra.rounded(.down)
        window.frame = target
        window.rootViewController?.view.frame = window.bounds
        window.layoutIfNeeded()
        await canvas.pump()
        _ = try await positionBeforeSending(canvas, list: list, phase: "校准窗口后", earlier: false)
        let fitted = measure(list)
        XCTAssertGreaterThan(fitted.viewport.height, previous.viewport.height)
        XCTAssertGreaterThan(fitted.remaining, 1)
        XCTAssertTrue(hasReturn(canvas))
        _ = try XCTUnwrap(chat.readingOffset, diagnostic("校准后阅读位置", canvas, list))
        return list
    }

    private func timeline(_ canvas: A11yCanvas) throws -> UIScrollView {
        let views = BindPhoneLayoutCanvas.all(canvas.window).compactMap { $0 as? UIScrollView }
        return try XCTUnwrap(views.filter { !($0 is UITextView) && !$0.isHidden }
            .max { $0.bounds.height < $1.bounds.height })
    }

    /// 只用于准备。历史插入和窗口校准均可能改变可见范围，每步只定位一次，再连续两次实测。
    private func positionBeforeSending(_ canvas: A11yCanvas, list: UIScrollView, phase: String,
                                       earlier: Bool) async throws -> A11yNode {
        let label = earlier ? AppSearchTexts().text("agent.history.earlier") : "看看杯子"
        let initial = diagnostic("\(phase)定位前", canvas, list)
        let top = CGPoint(x: list.contentOffset.x, y: -list.adjustedContentInset.top)
        if list.contentOffset != top {
            list.setContentOffset(top, animated: false)
        }
        var previous: Bounds?
        var previousFrame: CGRect?
        var settled: A11yNode?
        let stable = await canvas.wait { nodes in
            let current = self.measure(list)
            guard list.window === canvas.window, !list.isDragging, !list.isDecelerating,
                  abs(list.contentOffset.y + list.adjustedContentInset.top) <= 1,
                  let node = nodes.first(where: {
                      $0.isElement && $0.label == label && !$0.frame.isEmpty && current.viewport.contains($0.frame)
                          && (!earlier || ($0.isButton && !$0.traits.contains(.notEnabled)))
                  }) else {
                previous = nil
                previousFrame = nil
                return false
            }
            defer {
                previous = current
                previousFrame = node.frame
            }
            guard previous == current, previousFrame == node.frame else { return false }
            settled = node
            return true
        }
        let report = initial + "\n" + diagnostic("\(phase)定位后", canvas, list)
        XCTContext.runActivity(named: phase) { activity in
            let attachment = XCTAttachment(string: report)
            attachment.lifetime = .keepAlways
            activity.add(attachment)
        }
        return try XCTUnwrap(stable ? settled : nil, report)
    }

    private func visibleReturn(_ canvas: A11yCanvas) -> Bool {
        let screen = UIAccessibility.convertToScreenCoordinates(canvas.window.bounds, in: canvas.window)
        return A11yTree.elements(canvas.root).contains {
            $0.isButton && $0.label.contains("回到底部") && !$0.traits.contains(.notEnabled)
                && !$0.frame.isEmpty && screen.contains($0.frame)
        }
    }

    private func diagnostic(_ phase: String, _ canvas: A11yCanvas, _ list: UIScrollView) -> String {
        let metric = measure(list)
        let earlier = AppSearchTexts().text("agent.history.earlier")
        let elements = A11yTree.elements(canvas.root)
        let frames = elements.filter {
            $0.label == earlier || $0.label == "看看杯子" || $0.label.contains("回到底部")
                || $0.label == ChatProgressStream.anchor || $0.label == "本机商品样例"
        }.map { "\($0.description) frame=\($0.frame) inViewport=\(metric.viewport.contains($0.frame))" }
        return ([
            "\(phase) viewport=\(metric.viewport) content=\(list.contentSize) remaining=\(metric.remaining)",
            "offset=\(list.contentOffset) bounds=\(list.bounds) insets=\(list.adjustedContentInset)",
        ] + frames + [A11yTree.dump(elements)]).joined(separator: "\n")
    }

    private func measure(_ list: UIScrollView) -> Bounds {
        let bounds = list.bounds.inset(by: list.adjustedContentInset)
        var viewport = UIAccessibility.convertToScreenCoordinates(bounds, in: list)
        if let window = list.window {
            viewport = viewport.intersection(UIAccessibility.convertToScreenCoordinates(window.bounds, in: window))
        }
        let content = CGRect(origin: .zero, size: list.contentSize)
        return Bounds(viewport: viewport, content: UIAccessibility.convertToScreenCoordinates(content, in: list))
    }

    private func visibleFirstQuestion(_ canvas: A11yCanvas, in viewport: CGRect,
                                      list: UIScrollView, phase: String) throws -> CGFloat {
        let first = try XCTUnwrap(A11yTree.elements(canvas.root).first {
            $0.label == "看看杯子" && !$0.frame.isEmpty && viewport.contains($0.frame)
        }, diagnostic(phase, canvas, list))
        return first.frame.midY - viewport.minY
    }

    private func hasReturn(_ canvas: A11yCanvas) -> Bool {
        A11yTree.elements(canvas.root).contains { $0.isButton && $0.label.contains("回到底部") }
    }
}

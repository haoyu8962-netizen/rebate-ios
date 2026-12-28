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
private final class ChatBeforeMeta: AgentServing {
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

@MainActor
final class ChatBusyResizeTests: XCTestCase {
    private struct Bounds: Equatable {
        let viewport: CGRect
        let height: CGFloat
        let remaining: CGFloat
    }

    func testWaitingForMetaAtFixedViewportDoesNotAbandonTheEarlierQuestion() async throws {
        try A11yTree.enable(self)
        let service = ChatBeforeMeta()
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
        let turn = Task { await chat.submit("看看京东商品") }
        defer { turn.cancel() }
        let pending = await canvas.wait { _ in service.waiting && chat.busy && chat.messages.count == 4 }
        XCTAssertTrue(pending, A11yTree.dump(A11yTree.elements(canvas.root)))
        await canvas.pump()
        let interim = measure(list)
        let feedback = A11yTree.elements(canvas.root).filter { $0.isButton && $0.label == "有帮助" }.count
        try service.release()
        let started = await canvas.wait { nodes in
            chat.canStop && chat.messages.count == 6 && nodes.contains { $0.label.contains(ChatProgressStream.first) }
        }
        XCTAssertTrue(started, A11yTree.dump(A11yTree.elements(canvas.root)))
        await canvas.pump()
        let final = measure(list)
        record(original, interim, final, feedback: feedback, location: diagnostic("收到首帧后", canvas, list))
        XCTAssertTrue(list.window === canvas.window)
        XCTAssertEqual(interim.viewport.height, original.viewport.height, accuracy: 1)
        XCTAssertEqual(final.viewport.height, original.viewport.height, accuracy: 1)
        XCTAssertGreaterThan(final.height, final.viewport.height)
        XCTAssertGreaterThan(final.remaining, 1, "未改变视口，收到新内容后不应自行追到末尾")
        XCTAssertTrue(hasReturn(canvas))
        XCTAssertNotNil(chat.readingOffset)
        let after = try visibleFirstQuestion(canvas, in: final.viewport, list: list, phase: "收到首帧后")
        XCTAssertEqual(after, anchor, accuracy: 1, "首题上方没有会随生成切换的反馈行，应仍在原处")
        XCTAssertEqual(service.source.sessions, ["existing"])
        XCTAssertNil(chat.problem)
    }

    private func mount(_ chat: AgentChatController) -> A11yCanvas {
        let actions = AgentActions(
            text: { AgentDraftTexts.feedback[$0] ?? AgentDraftTexts.page[$0] ?? AppSearchTexts().text($0) },
            search: { _ in XCTFail("意外搜索") }, quota: { _ in XCTFail("意外额度动作") },
            open: { _ in XCTFail("意外跳转") }, buy: { _ in XCTFail("意外购买") },
            prepare: { _, data in data }, consent: [:],
            pasteResult: AnyView(Text(verbatim: "本机商品样例").frame(height: 352))
        )
        return A11yCanvas(AnyView(AgentScreen(chat: chat, actions: actions)))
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
        }.map { "\($0.description) frame=\($0.frame) inViewport=\(metric.viewport.contains($0.frame))" }
        return ([
            "\(phase) viewport=\(metric.viewport) content=\(list.contentSize) remaining=\(metric.remaining)",
            "offset=\(list.contentOffset) bounds=\(list.bounds) insets=\(list.adjustedContentInset)",
        ] + frames + [A11yTree.dump(elements)]).joined(separator: "\n")
    }

    private func measure(_ list: UIScrollView) -> Bounds {
        let bounds = list.bounds.inset(by: list.adjustedContentInset)
        let viewport = UIAccessibility.convertToScreenCoordinates(bounds, in: list)
        let remaining = list.contentSize.height - CouliSpacing.s4 - bounds.maxY
        return Bounds(viewport: viewport, height: list.contentSize.height, remaining: remaining)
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

    /// 中间帧是否隐藏反馈仅作诊断。若界面保留占位，也应以恢复后的实际阅读位置判定。
    private func record(_ before: Bounds, _ interim: Bounds, _ final: Bounds, feedback: Int, location: String) {
        let notes = "viewport=\(interim.viewport.height) content=\(before.height),\(interim.height),\(final.height) "
            + "interimFeedback=\(feedback) interimFits=\(interim.viewport.height > interim.height)"
        XCTContext.runActivity(named: "首帧等待期间的实际几何") { activity in
            let report = XCTAttachment(string: notes + "\n" + location)
            report.lifetime = .keepAlways
            activity.add(report)
        }
    }
}

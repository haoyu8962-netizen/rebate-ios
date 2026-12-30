import Agent
@testable import AgentCore
@testable import Couli
import DesignSystem
import SwiftUI
import UIKit
import XCTest

/// 真实 AgentScreen。用实际「加载更早的消息」进入与上滑共用的回看分支，绝不改写 SwiftUI 状态。
/// AppTests 不能合成手指。这里不声称验证了 DragGesture 的方向、阈值或触摸分发。
@MainActor
final class ChatProgressPage {
    private let canvas: A11yCanvas
    let source: ChatProgressStream
    let chat: AgentChatController
    private var submission: Task<Void, Never>?
    private var beforeLoading = ""

    init(history: Bool, source: ChatProgressStream? = nil, extraHeight: CGFloat = 0) async {
        let stream = source ?? ChatProgressStream(history: history)
        self.source = stream
        let access = AgentAvailability(config: """
        {"agent":{"enabled":true},"features":{"flags":{"agent.entry.visible":true}},
        "legal":{"ai_third_party":{"version":1}}}
        """)
        let controller = AgentChatController(remote: stream, availability: access)
        chat = controller
        await controller.open()
        // 正式页面在进度下方有独立的解析结果区。只填纯文本样例卡，不接触剪贴板。
        // 留出可滚动的内容，让同一进度在回看和回底两种位置均可看见。
        // 两段工具之间的真实商品卡需要更长的画布。同步增高末尾样例区，保留回看和回底的距离。
        let sample = AnyView(Text(verbatim: "本机商品样例").frame(height: 352 + extraHeight))
        let actions = AgentActions(
            text: { Self.text($0) }, search: { _ in XCTFail("意外搜索") }, quota: { _ in XCTFail("意外额度动作") },
            open: { _ in XCTFail("意外跳转") }, buy: { _ in XCTFail("意外购买") },
            prepare: { _, data in data }, consent: [:], pasteResult: history ? sample : nil
        )
        canvas = A11yCanvas(AnyView(AgentScreen(chat: controller, actions: actions)), height: 844 + extraHeight)
        await canvas.pump()
        XCTAssertNil(controller.problem)
        XCTAssertFalse(controller.busy)
    }

    private static func text(_ key: String) -> String {
        AgentDraftTexts.feedback[key] ?? AgentDraftTexts.page[key] ?? AppSearchTexts().text(key)
    }

    func close() {
        chat.invalidate()
        submission?.cancel()
        canvas.close()
    }

    var elements: [A11yNode] {
        A11yTree.elements(canvas.root)
    }

    var dump: String {
        let nodes = A11yTree.nodes(canvas.root)
        let locations = nodes.filter { $0.isElement || !$0.label.isEmpty }.map {
            "\($0.description) 可聚焦=\($0.isElement) frame=\($0.frame)"
        }
        return [
            A11yTree.dump(elements),
            "olderPages=\(source.olderPages) messages=\(chat.messages.count) busy=\(chat.busy)",
            "加载前 \(beforeLoading)",
            "失败时 \(scrollLayout())",
            locations.joined(separator: "\n"),
        ].joined(separator: "\n")
    }

    /// 只观察实际滚动容器。包含未溢出的容器，便于区分没有滚动空间和已经离开底部。
    private func scrollLayout() -> String {
        var rows: [String] = []
        func visit(_ view: UIView) {
            if let scroll = view as? UIScrollView, !(scroll is UITextView) {
                let rect = UIAccessibility.convertToScreenCoordinates(scroll.bounds, in: scroll)
                rows.append("viewport=\(rect) content=\(scroll.contentSize) offset=\(scroll.contentOffset) "
                    + "insets=\(scroll.adjustedContentInset) distance=\(distanceToBottom(scroll))")
            }
            view.subviews.forEach { visit($0) }
        }
        visit(canvas.window)
        return rows.joined(separator: "\n")
    }

    var back: A11yNode? {
        elements.first { $0.isButton && $0.label.contains(Self.text("agent.back_to_bottom")) }
    }

    var hint: String {
        Self.text("agent.streaming_hint")
    }

    private func tap(_ button: A11yNode?) throws {
        let node = try XCTUnwrap(button, dump)
        XCTAssertTrue(node.isButton, node.description)
        XCTAssertFalse(node.traits.contains(.notEnabled), node.description)
        XCTAssertTrue(A11yTree.activate(node), node.description)
    }

    func wait(_ description: String, until condition: () -> Bool) async throws {
        let ready = await canvas.wait { _ in condition() }
        if !ready {
            // 已经判定失败才渲染，不改变等待轮次、滚动状态或断言结果。
            let frame = ProductVisualRender.image(canvas.window)
            XCTContext.runActivity(named: description) { activity in
                let shot = XCTAttachment(image: frame)
                shot.name = "助手窗口-\(description)"
                shot.lifetime = .keepAlways
                activity.add(shot)
            }
        }
        _ = try XCTUnwrap(ready ? true : nil, "\(description)\n\(dump)")
    }

    func startWhileReading() async throws {
        beforeLoading = scrollLayout()
        try tap(elements.first { $0.label == Self.text("agent.history.earlier") && $0.isButton })
        try await wait("加载历史后须已脱离跟随") {
            source.olderPages == 1 && chat.messages.count == 4 && !chat.busy && back != nil
        }
        // composer 的发送按钮会主动回底。以控制器公开入口注入可暂停流，保持真实的回看状态。
        let active = chat
        submission = Task { await active.submit("看看京东商品") }
        try await awaitStart(ChatProgressStream.first)
        XCTAssertEqual(source.sessions, ["existing"])
        XCTAssertNotNil(back, "前置不满足：发送后已回底\n\(dump)")
    }

    func sendAtBottom(_ title: String) async throws {
        chat.draft = "比较一下容量"
        await canvas.pump()
        try tap(elements.first { $0.id == "agent.send" })
        try await awaitStart(title)
        XCTAssertNil(back, dump)
    }

    private func awaitStart(_ title: String) async throws {
        try await wait("第 2 帧必须实际显示 \(title)") {
            chat.canStop && elements.contains { $0.label.contains(title) }
        }
        await canvas.pump()
        XCTAssertNil(chat.problem)
        XCTAssertTrue(chat.busy)
        XCTAssertTrue(chat.sending)
    }

    func resolve(_ phase: ChatProgressStream.Phase) async throws {
        try source.resolve(phase)
        try await wait("第 3 帧后必须已收到第 4 帧") {
            chat.suggestions.map(\.title) == [ChatProgressStream.marker]
        }
        await canvas.pump()
        XCTAssertNil(chat.problem)
        XCTAssertTrue(chat.sending)
        XCTAssertTrue(chat.busy, "工具已结束，回复尚未结束")
    }

    func returnToBottom(_ timeline: UIScrollView) async throws {
        try tap(back)
        try await wait("点回到底部后实际到达末尾，不能只隐藏按钮") {
            back == nil && distanceToBottom(timeline) <= 1
        }
        await canvas.pump()
        XCTAssertLessThanOrEqual(distanceToBottom(timeline), 1, "布局稳定后仍须处于底部")
        XCTAssertTrue(chat.sending)
    }

    func finishAndStartNew() async throws {
        try source.finish()
        try await wait("完成本轮才能新建会话") {
            !chat.busy && chat.messages.last?.text == "已完成本次比较。"
        }
        try tap(elements.first { $0.id == "agent.new" })
        try await expectCleared()
    }

    func expectCleared() async throws {
        try await wait("旧会话清空后显示欢迎区") {
            !chat.busy && chat.messages.isEmpty && A11yTree.node("agent.welcome", in: canvas.root) != nil
        }
        await canvas.pump()
        XCTAssertTrue(chat.suggestions.isEmpty)
        XCTAssertNil(chat.toolStatus)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertFalse(chat.sending)
    }

    func timeline() throws -> UIScrollView {
        func collect(_ view: UIView) -> [UIScrollView] {
            var result = view.subviews.flatMap { collect($0) }
            if let scroll = view as? UIScrollView, !(scroll is UITextView),
               scroll.bounds.height > 0, scroll.contentSize.height > scroll.bounds.height + 1 {
                result.append(scroll)
            }
            return result
        }
        let scrolls = collect(canvas.window)
        XCTAssertEqual(scrolls.count, 1, "必须唯一定位助手时间线")
        return try XCTUnwrap(scrolls.first)
    }

    func distanceToBottom(_ scroll: UIScrollView) -> CGFloat {
        // scrollTo 将末尾标记对齐底边，标记外的 s4 留白可以留在视口外。
        let bottom = scroll.contentSize.height - CouliSpacing.s4 + scroll.adjustedContentInset.bottom
        return bottom - scroll.bounds.maxY
    }

    func visible(in scroll: UIScrollView) -> [A11yNode] {
        let viewport = UIAccessibility.convertToScreenCoordinates(scroll.bounds, in: scroll)
        return elements.filter { !$0.frame.isEmpty && viewport.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
    }
}

extension ChatProgressPage {
    func acceptNormal(_ ids: ClosedRange<Int>, until condition: () -> Bool) async throws {
        try source.deliverNormal(ids)
        try await wait("本轮第 \(ids.upperBound) 帧未到达", until: condition)
        await canvas.pump()
        XCTAssertTrue(chat.busy && chat.sending)
        XCTAssertNil(chat.problem)
        XCTAssertEqual(source.sessions, ["existing"])
    }
}

extension ChatProgressPage {
    /// 同一宿主的只读入口。窗口尺寸由独立测试修改，不重挂页面或修改阅读状态。
    var resizeCanvas: A11yCanvas {
        canvas
    }
}

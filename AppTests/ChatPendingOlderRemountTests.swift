import Agent
@testable import AgentCore
@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import SwiftUI
import UIKit
import XCTest

/// 同 ChatProgressStream 的内存边界。只挂起已发出的更早页，首屏与读屏树均由实际控制器、视图加载。
@MainActor
private final class HeldOlderHistory: AgentServing {
    let latestTurns: Int
    private(set) var calls: [ApiCall] = []
    private var pending: CheckedContinuation<Void, Never>?

    init(latestTurns: Int) {
        self.latestTurns = latestTurns
    }

    var waiting: Bool {
        pending != nil
    }

    func release() {
        let waiter = pending
        pending = nil
        waiter?.resume()
    }

    func request(_ call: ApiCall) async -> ApiResult {
        calls.append(call)
        switch (calls.count, call.operationId, call.query) {
        case (1, "getCurrentAgentSession", nil):
            return success(#"{"session":{"session_id":"existing"}}"#)
        case (2, "listAgentSessionMessages", nil):
            return history(11...(10 + latestTurns), latest: true)
        case (3, "listAgentSessionMessages", "cursor=before"):
            await withCheckedContinuation { pending = $0 }
            return history(1...10, latest: false)
        default:
            XCTFail("意外请求 \(call.operationId)")
            return .localReject(reason: "unexpected")
        }
    }

    private func history(_ rounds: ClosedRange<Int>, latest: Bool) -> ApiResult {
        let items = rounds.map { index in
            let time = String(format: "2026-10-06T10:00:%02d+08:00", index)
            return """
            {"message_id":"q\(index)","role":"user","text":"本机提问第\(index)轮",
             "created_at":"\(time)","cards":[],"finish_reason":null},
            {"message_id":"a\(index)","role":"assistant","text":"本机答复第\(index)轮",
             "created_at":"\(time)","cards":[],"finish_reason":"stop"}
            """
        }.joined(separator: ",")
        let next = latest ? #""before""# : "null"
        return success(#"{"expired":false,"next_cursor":\#(next),"items":[\#(items)]}"#)
    }

    private func success(_ data: String) -> ApiResult {
        .success(data: Data(data.utf8), traceId: nil, idempotencyKey: nil)
    }

    func replies(session _: String, body _: String) -> AsyncStream<AgentDelivery> {
        XCTFail("回看历史不应发出对话")
        return AsyncStream { $0.finish() }
    }

    func cancelReply() {}
}

/// 03 §7.2、§7.5。用户已点过加载更早，等待回包时重建相同尺寸的屏幕，未主动回底。
@MainActor
final class ChatPendingOlderRemountTests: XCTestCase {
    private struct Geometry: Equatable {
        let view: CGRect
        let height: CGFloat
        let remaining: CGFloat

        var fits: Bool {
            height > 0 && height <= view.height
        }
    }

    /// 契约 active 短页示例的条数。常规手机高度下只验证客户端能接受的短页边界。
    func testShortPageThatFitsWhileOlderRequestIsHeldDoesNotFollowOnRemount() async throws {
        try await exercise(latestTurns: 2, height: 844, shouldFit: true)
    }

    /// 当前服务端默认满 20 条才有更早页。合成高窗口使普通反馈行暂隐时确实由溢出变为能放下。
    func testDefaultPageThatTemporarilyFitsWhileOlderRequestIsHeldDoesNotFollowOnRemount() async throws {
        try await exercise(latestTurns: 10, height: 2100, shouldFit: true)
    }

    /// 同样的满页与请求，在常规手机窗口保持溢出，作为未触发首次放下分支的对照。
    func testDefaultPageStillOverflowsOnPhoneWhileOlderRequestIsHeld() async throws {
        try await exercise(latestTurns: 10, height: 844, shouldFit: false)
    }

    private func mount(_ chat: AgentChatController, height: CGFloat) -> A11yCanvas {
        let actions = AgentActions(
            text: { AgentDraftTexts.feedback[$0] ?? AgentDraftTexts.page[$0] ?? AppSearchTexts().text($0) },
            search: { _ in XCTFail("意外搜索") }, quota: { _ in XCTFail("意外额度动作") },
            open: { _ in XCTFail("意外跳转") }, buy: { _ in XCTFail("意外购买") },
            prepare: { _, data in data }, consent: [:]
        )
        return A11yCanvas(AnyView(AgentScreen(chat: chat, actions: actions)), width: 390, height: height)
    }

    private func timeline(_ canvas: A11yCanvas) throws -> UIScrollView {
        let views = BindPhoneLayoutCanvas.all(canvas.window).compactMap { $0 as? UIScrollView }
        return try XCTUnwrap(views.filter { !($0 is UITextView) && !$0.isHidden }
            .max { $0.bounds.height < $1.bounds.height })
    }

    private func geometry(_ list: UIScrollView) -> Geometry {
        let bounds = list.bounds.inset(by: list.adjustedContentInset)
        return Geometry(view: UIAccessibility.convertToScreenCoordinates(bounds, in: list),
                        height: list.contentSize.height,
                        remaining: list.contentSize.height - CouliSpacing.s4 - bounds.maxY)
    }

    private func earlier(_ nodes: [A11yNode], in view: CGRect, enabled: Bool) -> A11yNode? {
        let title = AppSearchTexts().text("agent.history.earlier")
        return nodes.first {
            $0.isElement && $0.isButton && $0.label == title && !$0.frame.isEmpty && view.contains($0.frame)
                && $0.traits.contains(.notEnabled) != enabled
        }
    }

    private func start(_ canvas: A11yCanvas, chat: AgentChatController,
                       service: HeldOlderHistory) async throws -> Geometry {
        await canvas.pump()
        let list = try timeline(canvas)
        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: -list.adjustedContentInset.top), animated: false)
        let ready = await canvas.wait { nodes in
            guard !chat.busy, chat.earlier == "before" else { return false }
            return self.earlier(nodes, in: self.geometry(list).view, enabled: true) != nil
        }
        XCTAssertTrue(ready)
        let initial = geometry(list)
        let nodes = A11yTree.elements(canvas.root)
        let button = try XCTUnwrap(earlier(nodes, in: initial.view, enabled: true))
        XCTAssertNil(chat.readingOffset)
        XCTAssertEqual(service.calls.count, 2)
        XCTAssertEqual(chat.messages.map(\.id), (11...(10 + service.latestTurns)).flatMap { ["q\($0)", "a\($0)"] })
        XCTAssertTrue(A11yTree.activate(button))
        let sent = await canvas.wait { _ in service.waiting && chat.busy && chat.readingOffset != nil }
        _ = try XCTUnwrap(sent ? true : nil, "请求应已挂起，点击已进入回看，尚未回包")
        XCTAssertEqual(service.calls.last?.query, "cursor=before")
        XCTAssertFalse(chat.sending)
        return initial
    }

    private func exercise(latestTurns: Int, height: CGFloat, shouldFit: Bool) async throws {
        try A11yTree.enable(self)
        let service = HeldOlderHistory(latestTurns: latestTurns)
        let config = AgentAvailability(config: """
        {"agent":{"enabled":true},"features":{"flags":{"agent.entry.visible":true}},
        "legal":{"ai_third_party":{"version":1}}}
        """)
        let chat = AgentChatController(remote: service, availability: config)
        defer {
            chat.invalidate()
            service.release()
        }
        await chat.open()
        let generation = chat.readingGeneration
        let original = mount(chat, height: height)
        defer {
            if original.window.rootViewController != nil {
                original.close()
            }
        }
        let initial = try await start(original, chat: chat, service: service)
        let size = original.window.bounds.size
        original.close()
        XCTAssertNil(original.window.rootViewController)
        XCTAssertNotNil(chat.readingOffset)
        XCTAssertTrue(service.waiting && chat.busy)
        let rebuilt = mount(chat, height: height)
        defer { rebuilt.close() }
        XCTAssertFalse(original.window === rebuilt.window)
        XCTAssertEqual(rebuilt.window.bounds.size, size)
        let pending = try await checkPending(rebuilt, chat: chat, service: service)
        XCTAssertEqual(pending.view.height, initial.view.height, accuracy: 1)
        XCTAssertEqual(pending.view.width, initial.view.width, accuracy: 1)
        if latestTurns == 10 {
            XCTAssertGreaterThan(initial.remaining, 1, "满页在点按前应确实溢出")
        }
        XCTAssertEqual(pending.fits, shouldFit, "等待期实测 \(pending)")
        try await checkReturned(rebuilt, chat: chat, service: service, initial: initial, pending: pending)
        XCTAssertEqual(chat.readingGeneration, generation)
        XCTAssertEqual(rebuilt.window.bounds.size, size)
    }

    private func checkPending(_ screen: A11yCanvas, chat: AgentChatController,
                              service: HeldOlderHistory) async throws -> Geometry {
        await screen.pump()
        let list = try timeline(screen)
        let before = geometry(list)
        await screen.pump(0.15)
        let value = geometry(list)
        XCTAssertEqual(before, value, "同尺寸重挂后内容必须先稳定")
        XCTAssertTrue(service.waiting && chat.busy && !chat.sending)
        XCTAssertEqual(service.calls.count, 3)
        XCTAssertEqual(chat.earlier, "before")
        XCTAssertEqual(chat.messages.count, service.latestTurns * 2)
        XCTAssertGreaterThan(value.height, 0)
        XCTAssertEqual(list.contentOffset.y + list.adjustedContentInset.top, 0, accuracy: 1)
        let nodes = A11yTree.elements(screen.root)
        XCTAssertNotNil(earlier(nodes, in: value.view, enabled: false), "在途的加载入口不可再次点按")
        if value.fits {
            let label = "本机提问第\(10 + service.latestTurns)轮"
            XCTAssertTrue(nodes.contains { $0.label == label && !$0.frame.isEmpty && value.view.contains($0.frame) })
        }
        return value
    }

    private func checkReturned(_ screen: A11yCanvas, chat: AgentChatController, service: HeldOlderHistory,
                               initial: Geometry, pending: Geometry) async throws {
        let interimOffset = chat.readingOffset
        service.release()
        let ids = (1...(service.latestTurns + 10)).flatMap { ["q\($0)", "a\($0)"] }
        let ready = await screen.wait { _ in !chat.busy && chat.messages.map(\.id) == ids }
        XCTAssertTrue(ready, "须先收到真实更早页并完成合并")
        await screen.pump()
        let list = try timeline(screen)
        let final = geometry(list)
        let nodes = A11yTree.elements(screen.root)
        let older = (1...10).map { "本机提问第\($0)轮" }
        let visible = nodes.filter { !$0.frame.isEmpty && final.view.contains($0.frame) }
        let text = """
        初始 \(initial)
        等待中 \(pending) 回看位置 \(String(describing: interimOffset))
        回包后 \(final) 回看位置 \(String(describing: chat.readingOffset))
        \(A11yTree.dump(visible))
        """
        let attachment = XCTAttachment(string: text)
        attachment.name = "older-remount-geometry"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(final.view.height, initial.view.height, accuracy: 1)
        XCTAssertGreaterThan(final.height, final.view.height + CouliSpacing.s4)
        XCTAssertGreaterThan(final.remaining, 1, text)
        XCTAssertTrue(visible.contains { older.contains($0.label) }, text)
        XCTAssertTrue(visible.contains {
            $0.isButton && $0.label.contains("回到底部") && !$0.traits.contains(.notEnabled)
        }, text)
        XCTAssertNotNil(chat.readingOffset, text)
        XCTAssertNil(chat.earlier)
        XCTAssertNil(chat.problem)
        XCTAssertEqual(service.calls.map(\.operationId),
                       ["getCurrentAgentSession", "listAgentSessionMessages", "listAgentSessionMessages"])
        XCTAssertEqual(service.calls.map(\.query), [nil, nil, "cursor=before"])
    }
}

import Agent
import AgentCore
import ClientCore
import Config
@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import Router
import Session
import SwiftUI
import UIKit
import XCTest

/// 04 §6.5，Limit 缺省 20 条，BR-AI-15 单会话最多 30 轮。各页内部从早到晚。
private enum DeepHistory {
    static let session = "019a0000-0000-7000-8000-000000000100"
    static let current = "/v1/agent/sessions/current"
    static let messages = "/v1/agent/sessions/\(session)/messages"

    static func id(_ index: Int) -> String {
        String(format: "019a0000-0000-7000-8000-%012d", index)
    }

    static func question(_ round: Int) -> String {
        let title = "历史提问第\(round)轮"
        if round == 16 {
            return title + "，能帮我比较这几种不同容量的保温杯吗？我平时步行通勤，周末还会出门郊游，想要轻巧耐用又方便清洗的款式。"
        }
        return title + String(repeating: "，还想看看不同的颜色", count: round < 11 ? round % 4 : 0)
    }

    static func answer(_ round: Int) -> String {
        let title = "历史回答第\(round)轮。"
        let length = round <= 10 ? 1 : round <= 20 ? round % 4 : 6 + round % 5
        return title + String(repeating: "可以先比较容量和重量，再看清洗是否方便。", count: length)
    }

    private static func page(_ rounds: ClosedRange<Int>, before: String?) -> String {
        let rows = rounds.flatMap { round in
            [round * 2 - 1, round * 2].map { index in
                let user = index % 2 == 1
                let second = String(format: "%02d", index - 1)
                return """
                {"message_id":"\(id(index))","role":"\(user ? "user" : "assistant")",
                 "created_at":"2026-10-06T10:00:\(second)+08:00","cards":[],
                 "text":"\(user ? question(round) : answer(round))","finish_reason":\(user ? "null" : "\"stop\"")}
                """
            }
        }
        let cursor = before.map { "\"\($0)\"" } ?? "null"
        return #"{"items":[\#(rows.joined(separator: ","))],"expired":false,"next_cursor":\#(cursor)}"#
    }

    static func install() {
        let sessionData = """
        {"session":{"session_id":"\(session)","started_at":"2026-10-06T10:00:00+08:00",
         "last_active_at":"2026-10-06T10:00:58+08:00"}}
        """
        let replies = [
            current: sessionData,
            messages: page(21...30, before: "middle"),
            messages + "?cursor=middle": page(11...20, before: "early"),
            messages + "?cursor=early": page(1...10, before: nil),
        ]
        WalletStubProtocol.install { request in
            let path = request.path + (request.query.isEmpty ? "" : "?" + request.query)
            guard request.method == "GET", let data = replies[path] else {
                return .http(status: 400, body: "{}", headers: [:])
            }
            return .envelope(code: 0, data: data, headers: [:])
        }
    }

    static func checkRequests() {
        let calls = WalletStubProtocol.requests
        XCTAssertEqual(calls.map(\.method), ["GET", "GET", "GET", "GET"])
        XCTAssertEqual(calls.map(\.path), [current, messages, messages, messages])
        XCTAssertEqual(calls.map(\.query), ["", "", "cursor=middle", "cursor=early"])
    }
}

/// 03 §7.2、§7.5。模拟切换标签导致的页面重建，复用同一个 AppAgentSession。
/// 测试负责初始滚动并记录实测位置，重建后不再设置滚动位置。实际手势由 UITests 验。
@MainActor
final class AgentDeepHistoryRemountTests: XCTestCase {
    private struct Device: DeviceCredentials {
        let deviceId: String? = "deep-history"
        let installSecret: String? = "deep-history"
    }

    private let available = AgentAvailability(config: """
    {"agent":{"enabled":true},"features":{"flags":{"agent.entry.visible":true}},
     "legal":{"ai_third_party":{"version":1}}}
    """)
    private let session = AppAgentSession()
    private lazy var client = makeClient()
    private var canvas: A11yCanvas?

    override func setUp() async throws {
        WalletStubProtocol.reset()
        try A11yTree.enable(self)
        DeepHistory.install()
    }

    override func tearDown() async throws {
        unmount()
        WalletStubProtocol.reset()
    }

    private func makeClient() -> ApiClient {
        ApiClient(
            identity: ClientIdentity(platform: "ios", appVersion: "1.0.0", build: "1", channel: "c"),
            context: {
                let url = URL(string: "https://fixture.invalid")
                return NetworkContext(
                    privacy: PrivacyRaw.full, environmentSettled: true, credentialsReadable: true,
                    update: UpdateRaw.supported, apiBaseURL: url, streamBaseURL: url
                )
            },
            device: Device(), tokens: MemorySessionTokens(access: "at", refresh: "rt", scope: "full", account: "A"),
            pendingKeys: PendingKeyStore(backend: MemoryPendingKeyBackend(), clock: { 0 }),
            configuration: WalletStubProtocol.configuration()
        )
    }

    private var owner: RequestOwnership {
        client.currentOwnership(credentialsReadable: true)
    }

    private func page() -> AppAgentPage {
        AppAgentPage(session: session, client: client, owner: owner, availability: available,
                     entry: RouteDestination(route: "AgentChat"), trade: nil)
    }

    private func unmount() {
        canvas?.close()
        canvas = nil
    }

    private func mount(_ page: AppAgentPage) async -> A11yCanvas {
        unmount()
        let texts = AppSearchTexts()
        let actions = AgentActions(
            text: { AgentDraftTexts.feedback[$0] ?? AgentDraftTexts.page[$0] ?? texts.text($0) },
            search: { _ in XCTFail("意外搜索") }, quota: { _ in XCTFail("意外跳转") },
            open: { _ in XCTFail("意外打开商品") }, buy: { _ in XCTFail("意外购买") },
            prepare: { _, data in data }, consent: [:]
        )
        let screen = A11yCanvas(AnyView(AgentScreen(chat: page.chat, actions: actions)), height: 844)
        canvas = screen
        await screen.pump()
        return screen
    }

    private func timeline(_ screen: A11yCanvas) throws -> UIScrollView {
        let views = BindPhoneLayoutCanvas.all(screen.window).compactMap { $0 as? UIScrollView }
        return try XCTUnwrap(views.filter { !($0 is UITextView) && !$0.isHidden }
            .max { $0.bounds.height < $1.bounds.height })
    }

    private func returnButton(_ nodes: [A11yNode]) -> A11yNode? {
        nodes.first { $0.isButton && $0.label.contains("回到底部") }
    }

    private func load(_ chat: AgentChatController) async {
        await chat.open()
        XCTAssertEqual(chat.messages.map(\.id), (41...60).map(DeepHistory.id))
        XCTAssertEqual(chat.earlier, "middle")
        await chat.refresh(older: true)
        XCTAssertEqual(chat.messages.map(\.id), (21...60).map(DeepHistory.id))
        XCTAssertEqual(chat.earlier, "early")
        await chat.refresh(older: true)
        XCTAssertEqual(chat.messages.map(\.id), (1...60).map(DeepHistory.id))
        XCTAssertNil(chat.earlier)
        XCTAssertNil(chat.readingOffset)
        DeepHistory.checkRequests()
    }

    private func viewport(_ list: UIScrollView, on screen: A11yCanvas) -> CGRect {
        XCTAssertTrue(list.window === screen.window)
        return UIAccessibility.convertToScreenCoordinates(list.bounds.inset(by: list.adjustedContentInset), in: list)
    }

    private func question(_ round: Int, in nodes: [A11yNode]) -> CGRect? {
        let text = DeepHistory.question(round)
        return nodes.first { $0.isElement && $0.label == text && !$0.frame.isEmpty }?.frame
    }

    private func move(_ list: UIScrollView, by step: CGFloat) {
        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: list.contentOffset.y + step), animated: false)
    }

    /// 第一行前已无分页按钮。844 高、标准字号使用普通页顶间距。
    /// 以同一列表的第一条用户消息校准系统返回的是文字框还是含内边距的整行。
    private func calibrate(_ list: UIScrollView, on screen: A11yCanvas) async throws -> CGFloat {
        move(list, by: -list.contentOffset.y - list.adjustedContentInset.top)
        let atStart = await screen.wait { nodes in
            let view = self.viewport(list, on: screen)
            guard let first = self.question(1, in: nodes) else { return false }
            return abs(list.contentOffset.y + list.adjustedContentInset.top) < 1 && view.contains(first)
        }
        XCTAssertTrue(atStart, "须先到达三页拼接后的首条消息")
        await screen.pump()
        let first = try XCTUnwrap(question(1, in: A11yTree.elements(screen.root)))
        let inset = first.minY - viewport(list, on: screen).minY - CouliSpacing.s4
        XCTAssertLessThanOrEqual(min(abs(inset), abs(inset - CouliSpacing.s3)), 2, "用户行顶部实测差值 \(inset)")
        return inset
    }

    /// 逐屏量到中段，避免在还未生成的惰性行上按总高度百分比猜坐标。
    private func reachMiddle(_ list: UIScrollView, on screen: A11yCanvas) async throws -> CGRect {
        for _ in 0..<36 {
            let view = viewport(list, on: screen)
            if let row = question(16, in: A11yTree.elements(screen.root)), view.contains(row) {
                await screen.pump()
                let full = try XCTUnwrap(question(16, in: A11yTree.elements(screen.root)))
                if viewport(list, on: screen).contains(full) {
                    return full
                }
            }
            move(list, by: view.height / 3)
            await screen.pump(0.09)
        }
        return try XCTUnwrap(nil, "未能在初次滚动中完整看到第 16 轮提问")
    }

    private struct Marker {
        let distance: CGFloat
        let relativeTop: CGFloat
        let questionBottom: CGFloat
        let nextTop: CGFloat
    }

    private func measure(_ screen: A11yCanvas, clipped: Bool) async throws -> Marker {
        let list = try timeline(screen)
        let inset = try await calibrate(list, on: screen)
        let full = try await reachMiddle(list, on: screen)
        let target = clipped ? -(inset + full.height / 3) : CouliSpacing.s4
        move(list, by: full.minY - inset - viewport(list, on: screen).minY - target)
        await screen.pump()
        let view = viewport(list, on: screen)
        let nodes = A11yTree.elements(screen.root)
        let row = try XCTUnwrap(question(16, in: nodes))
        let next = try XCTUnwrap(question(17, in: nodes))
        XCTAssertTrue(view.contains(next))
        XCTAssertGreaterThan(full.height, next.height)
        let distance = list.contentOffset.y + list.adjustedContentInset.top
        XCTAssertGreaterThan(distance, view.height)
        XCTAssertGreaterThan(list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.maxY, view.height)
        // 顶部有截断时，辅助功能树也可能裁切文字框。底边仍可见，以完整高度反推整行顶边。
        let bottom = row.maxY - view.minY
        let relativeTop = bottom - full.height - inset
        XCTAssertEqual(relativeTop, target, accuracy: 2)
        XCTAssertGreaterThan(bottom, 0)
        XCTAssertLessThan(bottom, view.height)
        if clipped {
            XCTAssertLessThan(bottom - full.height, 0)
            XCTAssertLessThan(relativeTop, 0)
        } else {
            XCTAssertTrue(view.contains(row))
            XCTAssertGreaterThan(relativeTop, 0)
        }
        return Marker(distance: distance, relativeTop: relativeTop,
                      questionBottom: bottom, nextTop: next.minY - view.minY)
    }

    private func verify(_ marker: Marker, on screen: A11yCanvas) async throws {
        let list = try timeline(screen)
        let reached = await screen.wait { nodes in
            let view = self.viewport(list, on: screen)
            guard let row = self.question(16, in: nodes), let next = self.question(17, in: nodes),
                  self.returnButton(nodes) != nil, view.intersects(row), view.contains(next) else { return false }
            return abs(row.maxY - view.minY - marker.questionBottom) <= 2
                && abs(next.minY - view.minY - marker.nextTop) <= 2
        }
        XCTAssertTrue(reached, "重挂后须在原位置看到第 16、17 轮提问")
        await screen.pump()
        let nodes = A11yTree.elements(screen.root)
        let view = viewport(list, on: screen)
        let distance = list.contentOffset.y + list.adjustedContentInset.top
        let detail = """
        初始距内容顶 \(marker.distance)，重建后 \(distance)，原整行相对顶部 \(marker.relativeTop)
        第 16 轮原底边 \(marker.questionBottom)，第 17 轮原顶边 \(marker.nextTop)，现视口 \(view)
        """ + nodes.filter { $0.label.hasPrefix("历史提问") && view.intersects($0.frame) }
            .map { "\n\($0.label.prefix(9)) \($0.frame)" }.joined()
        let evidence = XCTAttachment(string: detail)
        evidence.name = "deep-history-geometry"
        evidence.lifetime = .keepAlways
        add(evidence)
        let row = try XCTUnwrap(question(16, in: nodes), detail)
        let next = try XCTUnwrap(question(17, in: nodes), detail)
        XCTAssertTrue(view.intersects(row) && view.contains(next), detail)
        XCTAssertEqual(row.maxY - view.minY, marker.questionBottom, accuracy: 2)
        XCTAssertEqual(next.minY - view.minY, marker.nextTop, accuracy: 2)
        XCTAssertNotNil(returnButton(nodes))
    }

    private func remount(clipped: Bool) async throws {
        let original = page()
        let chat = original.chat
        let identity = owner
        await load(chat)
        let generation = chat.readingGeneration
        let first = await mount(original)
        let marker = try await measure(first, clipped: clipped)
        let question = try XCTUnwrap(chat.messages.first { $0.fromUser && $0.text == DeepHistory.question(16) })
        XCTAssertEqual(question.id, DeepHistory.id(31))
        unmount()
        XCTAssertNil(first.window.rootViewController)
        chat.rememberReadingOffset(marker.distance, for: question.id, generation: generation,
                                   relativeTop: marker.relativeTop)
        XCTAssertEqual(chat.readingOffset, marker.distance)
        XCTAssertEqual(chat.readingAnchor?.message, question.id)
        XCTAssertEqual(chat.readingAnchor?.relativeTop, marker.relativeTop)
        let rebuilt = page()
        XCTAssertFalse(rebuilt === original)
        XCTAssertTrue(rebuilt.chat === chat)
        let screen = await mount(rebuilt)
        try await verify(marker, on: screen)
        XCTAssertEqual(chat.readingGeneration, generation)
        XCTAssertEqual(owner, identity)
        XCTAssertEqual(chat.messages.map(\.id), (1...60).map(DeepHistory.id))
        DeepHistory.checkRequests()
    }

    func testThreePagesKeepFullyVisibleMiddleQuestionAfterSameOwnerRemount() async throws {
        try await remount(clipped: false)
    }

    func testThreePagesKeepPartiallyClippedMiddleQuestionAfterSameOwnerRemount() async throws {
        try await remount(clipped: true)
    }
}

extension AgentDeepHistoryRemountTests {
    private func tapEarlier(_ screen: A11yCanvas, _ chat: AgentChatController, cursor: String,
                            start: Int) async throws {
        let list = try timeline(screen)
        let key = "agent.history.earlier"
        let title = AgentDraftTexts.feedback[key] ?? AgentDraftTexts.page[key] ?? AppSearchTexts().text(key)
        func visible(_ nodes: [A11yNode]) -> A11yNode? {
            let view = viewport(list, on: screen)
            return nodes.first {
                $0.isElement && $0.isButton && $0.label == title && !$0.traits.contains(.notEnabled)
                    && !$0.frame.isEmpty && view.contains($0.frame)
            }
        }
        XCTAssertEqual(chat.earlier, cursor)
        move(list, by: -list.contentOffset.y - list.adjustedContentInset.top)
        let ready = await screen.wait { nodes in !chat.busy && visible(nodes) != nil }
        XCTAssertTrue(ready, "加载更早的消息须可见且可点")
        let nodes = A11yTree.elements(screen.root)
        if cursor == "middle" {
            XCTAssertNil(returnButton(nodes), "程序滚到页顶时还未主动进入回看")
        }
        let button = try XCTUnwrap(visible(nodes))
        XCTAssertTrue(A11yTree.activate(button))
        let expected = (start...60).map(DeepHistory.id)
        let loaded = await screen.wait { nodes in
            !chat.busy && chat.messages.map(\.id) == expected && self.returnButton(nodes) != nil
        }
        XCTAssertTrue(loaded, "点击后应加载一页并进入回看")
        XCTAssertEqual(chat.messages.map(\.id), expected)
        XCTAssertEqual(WalletStubProtocol.requests.last?.query, "cursor=" + cursor)
    }

    /// 仅点按更早按钮进入回看，初始屏的滚动交给 UIScrollView，不直接给控制器设置任何阅读位置。
    func testTwoVisibleEarlierButtonsKeepActualReadingPositionWhenPageIsRebuilt() async throws {
        let original = page()
        let chat = original.chat
        let identity = owner
        let first = await mount(original)
        let opened = await first.wait { _ in !chat.busy && chat.earlier == "middle" }
        XCTAssertTrue(opened)
        XCTAssertEqual(chat.messages.map(\.id), (41...60).map(DeepHistory.id))
        XCTAssertEqual(WalletStubProtocol.requests.map(\.query), ["", ""])
        XCTAssertNil(chat.readingOffset)
        await first.pump()
        let generation = chat.readingGeneration
        try await tapEarlier(first, chat, cursor: "middle", start: 21)
        try await tapEarlier(first, chat, cursor: "early", start: 1)
        XCTAssertNil(chat.earlier)
        DeepHistory.checkRequests()
        let marker = try await measure(first, clipped: true)
        XCTAssertNotNil(returnButton(A11yTree.elements(first.root)))
        unmount()
        XCTAssertNil(first.window.rootViewController)
        let rebuilt = page()
        XCTAssertFalse(rebuilt === original)
        XCTAssertTrue(rebuilt.chat === chat)
        let screen = await mount(rebuilt)
        try await verify(marker, on: screen)
        XCTAssertEqual(chat.readingGeneration, generation)
        XCTAssertEqual(owner, identity)
        XCTAssertEqual(chat.messages.map(\.id), (1...60).map(DeepHistory.id))
        DeepHistory.checkRequests()
    }
}

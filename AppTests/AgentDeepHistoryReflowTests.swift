@testable import Agent
import AgentCore
import ClientCore
import Config
@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
import Generated
import Router
import Session
import SwiftUI
import UIKit
import XCTest

/// 03 §7.2、§7.5。模拟切换标签导致的页面重建，复用同一个 AppAgentSession。
/// 测试负责初始滚动并记录实测位置，重建后不再设置滚动位置。实际手势由 UITests 验。
@MainActor
final class AgentDeepHistoryReflowTests: XCTestCase {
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
        ReflowHistory.install()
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

    private var actions: AgentActions {
        let texts = AppSearchTexts()
        let builder = AgentCardBuilder(hidden: true) { _ in XCTFail("滚动和重挂不得执行卡片动作") }
        return AgentActions(
            text: { AgentDraftTexts.feedback[$0] ?? AgentDraftTexts.page[$0] ?? texts.text($0) },
            search: { _ in XCTFail("意外搜索") }, quota: { _ in XCTFail("意外跳转") },
            open: { _ in XCTFail("意外打开商品") }, buy: { _ in XCTFail("意外购买") },
            prepare: { _, data in data }, consent: [:], card: builder.content
        )
    }

    private struct Layout {
        let width: CGFloat
        let size: DynamicTypeSize

        static let standard = Layout(width: 390, size: .large)
        static let narrow = Layout(width: 375, size: .accessibility1)
    }

    private func mount(_ page: AppAgentPage, _ layout: Layout) async -> A11yCanvas {
        unmount()
        let content = AgentScreen(chat: page.chat, actions: actions)
        let screen = A11yCanvas(AnyView(content), width: layout.width, height: 844, size: layout.size)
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
        XCTAssertEqual(chat.messages.map(\.id), (41...60).map(ReflowHistory.id))
        XCTAssertEqual(chat.earlier, "middle")
        await chat.refresh(older: true)
        XCTAssertEqual(chat.messages.map(\.id), (21...60).map(ReflowHistory.id))
        XCTAssertEqual(chat.earlier, "early")
        await chat.refresh(older: true)
        XCTAssertEqual(chat.messages.map(\.id), (1...60).map(ReflowHistory.id))
        XCTAssertNil(chat.earlier)
        let cards = chat.messages.flatMap(\.cards)
        XCTAssertEqual(cards.map(\.id), ["c1", "c2", "c3", "c4", "c5"])
        XCTAssertTrue(cards.allSatisfy { $0.info != nil })
        XCTAssertEqual(chat.messages.first { $0.id == ReflowHistory.id(32) }?.cards.first?.info, .earnings(nil))
        XCTAssertNil(chat.readingOffset)
        ReflowHistory.checkRequests()
    }

    private func viewport(_ list: UIScrollView, on screen: A11yCanvas) -> CGRect {
        XCTAssertTrue(list.window === screen.window)
        return UIAccessibility.convertToScreenCoordinates(list.bounds.inset(by: list.adjustedContentInset), in: list)
    }

    private func question(_ round: Int, in nodes: [A11yNode]) -> CGRect? {
        let text = ReflowHistory.question(round)
        return nodes.first { $0.isElement && $0.label == text && !$0.frame.isEmpty }?.frame
    }

    private func move(_ list: UIScrollView, by step: CGFloat) {
        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: list.contentOffset.y + step), animated: false)
    }

    private struct RowBounds: UIViewRepresentable {
        let marker: UIView

        func makeUIView(context _: Context) -> UIView {
            marker
        }

        func updateUIView(_: UIView, context _: Context) {}
    }

    private struct Metrics {
        let height: CGFloat
        let textHeight: CGFloat
        let textTop: CGFloat
        let textBottom: CGFloat

        /// 部分越过视口上沿时系统可能裁剪 AX 框。用仍可见的文字底边减去本次排版下的实测距离。
        func rowTop(_ text: CGRect, in view: CGRect) -> CGFloat {
            text.maxY - view.minY - textBottom
        }
    }

    /// 复用实际用户行。每种布局独立测量整行、文字和二者差值，不假设不同系统的 AX 框包含相同内边距。
    /// 844 高的宿主在这两档字号下都使用非紧凑排版。
    private func metrics(_ chat: AgentChatController, _ message: ChatMessage,
                         _ layout: Layout) async throws -> Metrics {
        let marker = UIView()
        let row = AgentMessageRow(chat: chat, actions: actions, message: message, compact: false) {
            XCTFail("不应打开举报")
        }
        .background(RowBounds(marker: marker).allowsHitTesting(false))
        .padding(.horizontal, CouliSpacing.s4)
        let screen = A11yCanvas(AnyView(row), width: layout.width, height: 844, size: layout.size)
        defer { screen.close() }
        await screen.pump()
        XCTAssertTrue(marker.window === screen.window)
        let frame = UIAccessibility.convertToScreenCoordinates(marker.bounds, in: marker)
        let text = try XCTUnwrap(question(16, in: A11yTree.elements(screen.root)))
        XCTAssertEqual(frame.width, layout.width - 2 * CouliSpacing.s4, accuracy: 2)
        XCTAssertTrue(frame.insetBy(dx: -1, dy: -1).contains(text))
        XCTAssertGreaterThan(text.height, 0)
        return Metrics(height: frame.height, textHeight: text.height,
                       textTop: text.minY - frame.minY, textBottom: text.maxY - frame.minY)
    }

    private func reachMiddle(_ list: UIScrollView, _ screen: A11yCanvas, _ metrics: Metrics) async throws -> CGRect {
        move(list, by: -list.contentOffset.y - list.adjustedContentInset.top)
        let atStart = await screen.wait { nodes in
            guard let first = self.question(1, in: nodes) else { return false }
            return self.viewport(list, on: screen).contains(first)
                && abs(list.contentOffset.y + list.adjustedContentInset.top) < 1
        }
        XCTAssertTrue(atStart)
        for _ in 0..<64 {
            let view = viewport(list, on: screen)
            if let row = question(16, in: A11yTree.elements(screen.root)), view.contains(row),
               abs(row.height - metrics.textHeight) <= 2 {
                await screen.pump()
                let measured = try XCTUnwrap(question(16, in: A11yTree.elements(screen.root)))
                if viewport(list, on: screen).contains(measured), abs(measured.height - metrics.textHeight) <= 2 {
                    return measured
                }
            }
            move(list, by: view.height / 3)
            await screen.pump(0.09)
        }
        return try XCTUnwrap(nil, "应先在实际列表中看到与独立测量相同高度的完整提问")
    }

    private struct Position {
        let distance: CGFloat
        let relativeTop: CGFloat
    }

    private func showsHistoryCard(_ nodes: [A11yNode], after question: CGRect, in view: CGRect) -> Bool {
        guard let label = DefaultTexts.text("agent.earnings.history") else { return false }
        return nodes.contains {
            $0.isElement && $0.label == label && $0.frame.minY > question.maxY && view.intersects($0.frame)
        }
    }

    private func measure(_ screen: A11yCanvas, metrics: Metrics, target: CGFloat) async throws -> Position {
        let list = try timeline(screen)
        let full = try await reachMiddle(list, screen, metrics)
        let relative = full.minY - viewport(list, on: screen).minY - metrics.textTop
        move(list, by: relative - target)
        await screen.pump()
        let view = viewport(list, on: screen)
        let nodes = A11yTree.elements(screen.root)
        let row = try XCTUnwrap(question(16, in: nodes))
        let top = metrics.rowTop(row, in: view)
        XCTAssertEqual(top, target, accuracy: 2)
        XCTAssertTrue(view.intersects(row))
        XCTAssertLessThan(top + metrics.height, view.height)
        if target < 0 {
            XCTAssertLessThan(top + metrics.textTop, 0)
        } else {
            XCTAssertTrue(view.contains(row))
            XCTAssertEqual(row.height, metrics.textHeight, accuracy: 2)
        }
        XCTAssertTrue(showsHistoryCard(nodes, after: row, in: view), "应看到第 16 轮对应的历史收益卡")
        let distance = list.contentOffset.y + list.adjustedContentInset.top
        XCTAssertGreaterThan(distance, view.height)
        XCTAssertGreaterThan(list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.maxY, view.height)
        return Position(distance: distance, relativeTop: top)
    }

    func testStandardToNarrowLargeTypeKeepsWholeQuestionTopWithHistoryCards() async throws {
        try await remount(from: .standard, to: .narrow, clipped: false)
    }

    func testNarrowLargeTypeToStandardKeepsClippedQuestionTopWithHistoryCards() async throws {
        try await remount(from: .narrow, to: .standard, clipped: true)
    }

    func testNarrowLargeTypeKeepsClippedQuestionWhenOnlyRemountingWithHistoryCards() async throws {
        try await remount(from: .narrow, to: .narrow, clipped: true)
    }
}

extension AgentDeepHistoryReflowTests {
    /// 03 §10.4 要保留阅读位置。跨字号的精确边界未规定，本轮验同一消息整行顶部 2pt。
    /// 排版变了，不要求绝对滚动距离、文字底边或下一条的位置不变。
    private func verify(_ position: Position, on screen: A11yCanvas, before: Metrics, after: Metrics) async throws {
        let list = try timeline(screen)
        let settled = await screen.wait { nodes in
            let view = self.viewport(list, on: screen)
            guard let row = self.question(16, in: nodes), view.intersects(row),
                  self.returnButton(nodes) != nil,
                  self.showsHistoryCard(nodes, after: row, in: view) else { return false }
            return abs(after.rowTop(row, in: view) - position.relativeTop) <= 2
        }
        await screen.pump()
        let nodes = A11yTree.elements(screen.root)
        let view = viewport(list, on: screen)
        let distance = list.contentOffset.y + list.adjustedContentInset.top
        let detail = """
        原排版 \(before)，重排后 \(after)，原整行顶边 \(position.relativeTop)
        距内容顶部从 \(position.distance) 到 \(distance)，新视口 \(view)
        """ + nodes.filter { $0.label.hasPrefix("历史提问") && view.intersects($0.frame) }
            .map { "\n\($0.label.prefix(9)) \($0.frame)" }.joined()
        let evidence = XCTAttachment(string: detail)
        evidence.name = "deep-history-reflow"
        evidence.lifetime = .keepAlways
        add(evidence)
        XCTAssertTrue(settled, detail)
        let row = try XCTUnwrap(question(16, in: nodes), detail)
        let top = after.rowTop(row, in: view)
        XCTAssertEqual(top, position.relativeTop, accuracy: 2)
        XCTAssertTrue(view.intersects(row))
        if position.relativeTop < 0 {
            XCTAssertLessThan(top + after.textTop, 0)
            XCTAssertGreaterThan(row.maxY, view.minY)
        } else {
            XCTAssertTrue(view.contains(row))
            XCTAssertEqual(row.height, after.textHeight, accuracy: 2)
            XCTAssertEqual(row.minY - view.minY - after.textTop, position.relativeTop, accuracy: 2)
        }
        XCTAssertTrue(showsHistoryCard(nodes, after: row, in: view))
        XCTAssertNotNil(returnButton(nodes))
    }

    private func remount(from source: Layout, to destination: Layout, clipped: Bool) async throws {
        let original = page()
        let chat = original.chat
        let identity = owner
        await load(chat)
        let generation = chat.readingGeneration
        let message = try XCTUnwrap(chat.messages.first { $0.fromUser && $0.text == ReflowHistory.question(16) })
        XCTAssertEqual(message.id, ReflowHistory.id(31))
        let before = try await metrics(chat, message, source)
        let after = try await metrics(chat, message, destination)
        if source.width == destination.width, source.size == destination.size {
            XCTAssertEqual(before.height, after.height, accuracy: 2)
        } else {
            XCTAssertGreaterThan(abs(before.height - after.height), CouliSpacing.s4, "重排必须确实改变整行高度")
        }
        let cut = max(before.textTop, after.textTop) + min(before.textHeight, after.textHeight) / 4
        let first = await mount(original, source)
        let position = try await measure(first, metrics: before, target: clipped ? -cut : CouliSpacing.s4)
        unmount()
        XCTAssertNil(first.window.rootViewController)
        chat.rememberReadingOffset(position.distance, for: message.id, generation: generation,
                                   relativeTop: position.relativeTop)
        XCTAssertEqual(chat.readingOffset, position.distance)
        XCTAssertEqual(chat.readingAnchor?.message, message.id)
        XCTAssertEqual(chat.readingAnchor?.relativeTop, position.relativeTop)
        let rebuilt = page()
        XCTAssertFalse(rebuilt === original)
        XCTAssertTrue(rebuilt.chat === chat)
        let screen = await mount(rebuilt, destination)
        try await verify(position, on: screen, before: before, after: after)
        XCTAssertEqual(chat.readingGeneration, generation)
        XCTAssertEqual(owner, identity)
        XCTAssertEqual(chat.messages.map(\.id), (1...60).map(ReflowHistory.id))
        ReflowHistory.checkRequests()
    }
}

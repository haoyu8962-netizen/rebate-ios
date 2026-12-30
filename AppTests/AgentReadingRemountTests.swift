import Agent
import AgentCore
import ClientCore
import Config
@testable import Couli
import CouliNetwork
import Foundation
import Router
import Session
import SwiftUI
import UIKit
import XCTest

/// 03 §7.2、§7.5。外壳重新创建 AppAgentPage，AppAgentSession 仍持有原来的控制器。
/// 这里按实际滚动距离给出回看起点。手势识别和标签栏点按由 AgentTimelineScrollUITests 验证。
@MainActor
final class AgentReadingRemountTests: XCTestCase {
    private struct Device: DeviceCredentials {
        let deviceId: String? = "reading-fixture"
        let installSecret: String? = "reading-fixture"
    }

    private let available = AgentAvailability(config: """
    {"agent":{"enabled":true,"examples":["本机示例"]},"features":{"flags":{"agent.entry.visible":true}},
     "legal":{"ai_third_party":{"version":1}}}
    """)
    private let historyPaths = ["/v1/agent/sessions/current", "/v1/agent/sessions/s/messages"]
    private let session = AppAgentSession()
    private lazy var client = makeClient()
    private var canvas: A11yCanvas?

    override func setUp() async throws {
        AppStubProtocol.reset()
        try A11yTree.enable(self)
        let current = #"{"code":0,"msg":"","trace_id":"t","data":{"session":{"session_id":"s"}}}"#
        let rows = (1...12).map { index in
            """
            {"message_id":"u\(index)","role":"user","text":"历史提问\(index)"},
            {"message_id":"a\(index)","role":"assistant","text":"历史回复\(index)"}
            """
        }.joined(separator: ",")
        let history = """
        {"code":0,"msg":"","trace_id":"t","data":{"items":[\(rows)],"expired":false}}
        """
        AppStubProtocol.install { request in
            switch request.path {
            case "/v1/agent/sessions/current": .json(status: 200, body: current)
            case "/v1/agent/sessions/s/messages": .json(status: 200, body: history)
            default: .json(status: 400, body: "{}")
            }
        }
    }

    override func tearDown() async throws {
        unmount()
        AppStubProtocol.reset()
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
            configuration: AppStubProtocol.configuration()
        )
    }

    private var owner: RequestOwnership {
        client.currentOwnership(credentialsReadable: true)
    }

    private var paths: [String] {
        AppStubProtocol.requests.map(\.path)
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
        let screen = A11yCanvas(AnyView(AgentScreen(chat: page.chat, actions: actions)), height: 720)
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

    private struct Marker {
        let distance: CGFloat
        let message: String
        let relativeY: CGFloat
    }

    private func measureMiddle(_ screen: A11yCanvas) async throws -> Marker {
        let list = try timeline(screen)
        let top = -list.adjustedContentInset.top
        let bottom = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
        XCTAssertGreaterThan(bottom - top, list.bounds.height)
        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: (top + bottom) / 2), animated: false)
        await screen.pump()
        let distance = list.contentOffset.y + list.adjustedContentInset.top
        let remaining = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.maxY
        XCTAssertGreaterThan(distance, list.bounds.height / 2)
        XCTAssertGreaterThan(remaining, list.bounds.height / 2)
        let visible = list.convert(list.bounds, to: screen.window)
        let questions = A11yTree.elements(screen.root).filter {
            $0.label.hasPrefix("历史提问") && !$0.frame.isEmpty && visible.contains($0.frame)
        }
        let marker = try XCTUnwrap(questions.min {
            abs($0.frame.midY - visible.midY) < abs($1.frame.midY - visible.midY)
        })
        return Marker(distance: distance, message: marker.label, relativeY: marker.frame.midY - visible.minY)
    }

    private func restoredReading() async throws -> (AgentChatController, A11yCanvas) {
        let original = page()
        let chat = original.chat
        await chat.open()
        XCTAssertEqual(chat.messages.last?.id, "a12")
        XCTAssertNil(chat.readingOffset)
        let generation = chat.readingGeneration
        let initial = await mount(original)
        let marker = try await measureMiddle(initial)
        unmount()
        XCTAssertNil(initial.window.rootViewController)
        chat.rememberReadingOffset(marker.distance, for: "a12", generation: generation)
        XCTAssertEqual(chat.readingOffset, marker.distance)
        let rebuilt = page()
        XCTAssertFalse(rebuilt === original)
        XCTAssertTrue(rebuilt.chat === chat)
        let screen = await mount(rebuilt)
        let list = try timeline(screen)
        let restored = await screen.wait { nodes in
            let visible = list.convert(list.bounds, to: screen.window)
            return self.returnButton(nodes) != nil && nodes.contains {
                $0.label == marker.message && visible.contains($0.frame)
                    && abs($0.frame.midY - visible.minY - marker.relativeY) <= 2
            }
        }
        XCTAssertTrue(restored, "应回到原问题所在行，\(marker.message)，\(A11yTree.dump(A11yTree.elements(screen.root)))")
        await screen.pump()
        XCTAssertEqual(list.contentOffset.y + list.adjustedContentInset.top, marker.distance, accuracy: 2)
        XCTAssertNotNil(returnButton(A11yTree.elements(screen.root)))
        XCTAssertEqual(chat.readingGeneration, generation)
        XCTAssertEqual(paths, historyPaths)
        return (chat, screen)
    }

    func testRebuiltPageRestoresSameQuestionWithoutReloadAndReturnButtonReachesLatestReply() async throws {
        let (chat, screen) = try await restoredReading()
        let list = try timeline(screen)
        let button = try XCTUnwrap(returnButton(A11yTree.elements(screen.root)))
        XCTAssertTrue(A11yTree.activate(button))
        let returned = await screen.wait { nodes in
            let visible = list.convert(list.bounds, to: screen.window)
            return self.returnButton(nodes) == nil && nodes.contains {
                $0.label == "历史回复12" && !$0.frame.isEmpty && visible.contains($0.frame)
            }
        }
        XCTAssertTrue(returned)
        XCTAssertNil(chat.readingOffset)
        XCTAssertEqual(paths, historyPaths)
    }

    private func assertNoOldContent(_ screen: A11yCanvas, declined: Bool = false) async {
        let clean = await screen.wait { nodes in
            let expected = declined ? nodes.contains { $0.isButton && $0.label.contains("重新同意") }
                : nodes.contains { $0.id == "agent.welcome" }
            return expected && self.returnButton(nodes) == nil && !nodes.contains {
                $0.id.hasPrefix("agent.message.") || $0.label.hasPrefix("历史提问") || $0.label.hasPrefix("历史回复")
            }
        }
        XCTAssertTrue(clean, A11yTree.dump(A11yTree.nodes(screen.root)))
    }

    func testNewChatFromRestoredPageLeavesOnlyWelcomeAcrossAnotherRemount() async throws {
        let (chat, screen) = try await restoredReading()
        let old = chat.readingGeneration
        let new = try XCTUnwrap(A11yTree.node("agent.new", in: screen.root))
        XCTAssertTrue(A11yTree.activate(new))
        await assertNoOldContent(screen)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertNotEqual(chat.readingGeneration, old)
        chat.rememberReadingOffset(12, for: "a12", generation: old)
        XCTAssertNil(chat.readingOffset)
        let next = page()
        XCTAssertTrue(chat === next.chat)
        let reopened = await mount(next)
        await assertNoOldContent(reopened)
        XCTAssertEqual(paths, historyPaths)
    }

    func testConfirmedWithdrawalErasesRestoredTimelineAndRemountDoesNotRequestHistory() async throws {
        let (chat, screen) = try await restoredReading()
        let old = chat.readingGeneration
        session.consentWithdrawn(owner)
        XCTAssertNotEqual(chat.readingGeneration, old)
        XCTAssertTrue(chat.messages.isEmpty && chat.consentDeclined)
        XCTAssertNil(chat.readingOffset)
        await assertNoOldContent(screen, declined: true)
        let next = page()
        XCTAssertTrue(chat === next.chat)
        let reopened = await mount(next)
        chat.rememberReadingOffset(22, for: "a12", generation: old)
        await assertNoOldContent(reopened, declined: true)
        XCTAssertNil(chat.readingOffset)
        XCTAssertEqual(paths, historyPaths)
    }

    func testSignOutDiscardsRestoredPositionAndGuestCanOnlyLoadItsOwnCurrentSessionOnce() async throws {
        let (chat, screen) = try await restoredReading()
        let old = chat.readingGeneration
        XCTAssertEqual(owner.account, "A")
        client.signOut()
        XCTAssertNil(owner.account)
        session.discardIfChanged(owner, availability: available)
        XCTAssertFalse(session.isActive)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertNil(chat.readingOffset)
        XCTAssertNotEqual(chat.readingGeneration, old)
        await assertNoOldContent(screen)
        XCTAssertEqual(paths, historyPaths)
        AppStubProtocol.install { _ in
            .json(status: 200, body: #"{"code":0,"msg":"","trace_id":"t","data":{"session":null}}"#)
        }
        let guest = page()
        XCTAssertFalse(chat === guest.chat)
        XCTAssertNotEqual(guest.chat.readingGeneration, old)
        let reopened = await mount(guest)
        await guest.chat.open()
        chat.rememberReadingOffset(88, for: "a12", generation: old)
        await assertNoOldContent(reopened)
        XCTAssertNil(guest.chat.readingOffset)
        XCTAssertEqual(paths, historyPaths + ["/v1/agent/sessions/current"])
    }
}

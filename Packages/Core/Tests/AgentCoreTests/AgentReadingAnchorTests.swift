@testable import AgentCore
import CouliNetwork
import Foundation
import XCTest

/// 沿用 AgentReadingPositionTests 的本机会话。消息顶部可以越过视口上沿，
/// 但内容滚动距离仍是非负数。两项几何信息须来自同一次有效观测。
@MainActor
final class AgentReadingAnchorTests: XCTestCase {
    private let initial = ["getCurrentAgentSession", "listAgentSessionMessages"]
    private let enabled = AgentAvailability(config: """
    {"agent":{"enabled":true},"features":{"flags":{"agent.entry.visible":true}},
     "legal":{"ai_third_party":{"version":5}}}
    """)

    private func ok(_ data: String = "{}") -> ApiResult {
        .success(data: Data(data.utf8), traceId: nil, idempotencyKey: nil)
    }

    private var history: [ApiResult] {
        [
            ok(#"{"session":{"session_id":"s"}}"#),
            ok("""
            {"items":[{"message_id":"u","role":"user","text":"本地问题"},
                      {"message_id":"a","role":"assistant","text":"本地回答"}],
             "expired":false,"next_cursor":"earlier"}
            """),
        ]
    }

    private func open(_ remote: FakeAgent) async -> AgentChatController {
        remote.answers = history
        let chat = AgentChatController(remote: remote, availability: enabled)
        await chat.open()
        XCTAssertEqual(chat.messages.map(\.id), ["u", "a"])
        XCTAssertEqual(remote.operations, initial)
        XCTAssertNil(chat.readingOffset)
        XCTAssertNil(chat.readingAnchor)
        return chat
    }

    private func check(
        _ chat: AgentChatController, offset: CGFloat, message: ChatMessage.ID, top: CGFloat,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(chat.readingOffset, offset, file: file, line: line)
        XCTAssertEqual(chat.readingAnchor?.message, message, file: file, line: line)
        XCTAssertEqual(chat.readingAnchor?.relativeTop, top, file: file, line: line)
    }

    func testVisibleAndPartiallyClippedMessagesRetainSignedTopAcrossReopen() async {
        let remote = FakeAgent()
        let chat = await open(remote)
        let generation = chat.readingGeneration
        chat.rememberReadingOffset(0, for: "u", generation: generation, relativeTop: 16.25)
        check(chat, offset: 0, message: "u", top: 16.25)
        chat.rememberReadingOffset(16.25, for: "u", generation: generation, relativeTop: 0)
        check(chat, offset: 16.25, message: "u", top: 0)
        chat.rememberReadingOffset(151.5, for: "a", generation: generation, relativeTop: -23.375)
        await chat.open()
        check(chat, offset: 151.5, message: "a", top: -23.375)
        XCTAssertEqual(chat.readingGeneration, generation)
        XCTAssertEqual(remote.operations, initial)
        XCTAssertTrue(remote.exchanges.isEmpty)
    }

    func testInvalidGeometryAndUnknownMessageNeverOverwriteEitherPart() async {
        let remote = FakeAgent()
        let chat = await open(remote)
        let generation = chat.readingGeneration
        chat.rememberReadingOffset(38, for: "u", generation: generation, relativeTop: -22)
        let nonfinite: [CGFloat] = [.nan, .infinity, -.infinity]
        for rejected in nonfinite {
            chat.rememberReadingOffset(91, for: "a", generation: generation, relativeTop: rejected)
            check(chat, offset: 38, message: "u", top: -22)
        }
        for rejected in nonfinite + [-1] {
            chat.rememberReadingOffset(rejected, for: "a", generation: generation, relativeTop: 33)
            check(chat, offset: 38, message: "u", top: -22)
        }
        chat.rememberReadingOffset(84, for: "missing", generation: generation, relativeTop: 1)
        check(chat, offset: 38, message: "u", top: -22)
        chat.rememberReadingOffset(nil, for: "missing", generation: generation)
        check(chat, offset: 38, message: "u", top: -22)
        XCTAssertEqual(remote.operations, initial)
        XCTAssertTrue(remote.exchanges.isEmpty)
    }

    func testOffsetOnlyDropsAnchorEvenForUnchangedDistanceAndReturnToEndClearsBoth() async {
        let remote = FakeAgent()
        let chat = await open(remote)
        let generation = chat.readingGeneration
        chat.rememberReadingOffset(40, for: "u", generation: generation, relativeTop: -24)
        check(chat, offset: 40, message: "u", top: -24)
        chat.rememberReadingOffset(40, for: "u", generation: generation)
        XCTAssertEqual(chat.readingOffset, 40)
        XCTAssertNil(chat.readingAnchor)
        chat.rememberReadingOffset(84, for: "a", generation: generation, relativeTop: 19)
        check(chat, offset: 84, message: "a", top: 19)
        chat.rememberReadingOffset(121, for: "a", generation: generation, relativeTop: nil)
        XCTAssertEqual(chat.readingOffset, 121)
        XCTAssertNil(chat.readingAnchor)
        chat.rememberReadingOffset(121, for: "a", generation: generation, relativeTop: -18)
        check(chat, offset: 121, message: "a", top: -18)
        chat.rememberReadingOffset(nil, for: "a", generation: generation)
        XCTAssertNil(chat.readingOffset)
        XCTAssertNil(chat.readingAnchor)
        XCTAssertEqual(chat.readingGeneration, generation)
        XCTAssertEqual(remote.operations, initial)
        XCTAssertTrue(remote.exchanges.isEmpty)
    }

    func testNewConversationAndInvalidationClearAnchorAndRejectLateCapture() async {
        for invalidating in [false, true] {
            let remote = FakeAgent()
            let chat = await open(remote)
            let old = chat.readingGeneration
            chat.rememberReadingOffset(33, for: "u", generation: old, relativeTop: -17)
            check(chat, offset: 33, message: "u", top: -17)
            if invalidating {
                chat.invalidate()
            } else {
                chat.newConversation()
            }
            XCTAssertNotEqual(chat.readingGeneration, old)
            XCTAssertTrue(chat.messages.isEmpty)
            XCTAssertNil(chat.readingAnchor)
            XCTAssertNil(chat.readingOffset)
            chat.rememberReadingOffset(52, for: "u", generation: old, relativeTop: -36)
            await chat.open()
            XCTAssertNil(chat.readingAnchor)
            XCTAssertNil(chat.readingOffset)
            XCTAssertEqual(remote.operations, initial)
            XCTAssertTrue(remote.exchanges.isEmpty)
        }
    }

    func testWithdrawalAndReconsentWithIdenticalIDsRejectOldAnchorAndOldReturnToEnd() async {
        let remote = FakeAgent()
        let chat = await open(remote)
        let old = chat.readingGeneration
        chat.rememberReadingOffset(143, for: "a", generation: old, relativeTop: -40)
        check(chat, offset: 143, message: "a", top: -40)
        chat.consentWithdrawn()
        let fresh = chat.readingGeneration
        XCTAssertNotEqual(fresh, old)
        XCTAssertTrue(chat.messages.isEmpty && chat.consentDeclined)
        XCTAssertNil(chat.readingAnchor)
        XCTAssertNil(chat.readingOffset)
        await chat.open()
        XCTAssertEqual(remote.operations, initial)
        remote.answers = [ok()] + history
        chat.askConsentAgain()
        await chat.answerConsent(true)
        XCTAssertEqual(chat.messages.map(\.id), ["u", "a"])
        XCTAssertEqual(chat.readingGeneration, fresh)
        chat.rememberReadingOffset(143, for: "a", generation: old, relativeTop: -40)
        XCTAssertNil(chat.readingAnchor)
        XCTAssertNil(chat.readingOffset)
        chat.rememberReadingOffset(90, for: "a", generation: fresh, relativeTop: 13)
        check(chat, offset: 90, message: "a", top: 13)
        chat.rememberReadingOffset(nil, for: "a", generation: old)
        check(chat, offset: 90, message: "a", top: 13)
        chat.rememberReadingOffset(108, for: "a", generation: old, relativeTop: -5)
        check(chat, offset: 90, message: "a", top: 13)
        chat.rememberReadingOffset(150, for: "a", generation: old)
        check(chat, offset: 90, message: "a", top: 13)
        XCTAssertEqual(remote.operations, initial + ["recordConsent"] + initial)
        XCTAssertTrue(remote.exchanges.isEmpty)
    }

    func testOlderPageKeepsAnchorButReplacementDropsItAndRejectsDepartedMessageCallbacks() async {
        let remote = FakeAgent()
        let chat = await open(remote)
        let generation = chat.readingGeneration
        chat.rememberReadingOffset(94, for: "a", generation: generation, relativeTop: 9)
        check(chat, offset: 94, message: "a", top: 9)
        remote.answers = [
            ok(#"{"items":[{"message_id":"p","role":"user","text":"以前的问题"}],"expired":false}"#),
            ok(#"{"items":[{"message_id":"b","role":"assistant","text":"当前回答"}],"expired":false}"#),
        ]
        await chat.refresh(older: true)
        XCTAssertEqual(remote.calls.last?.query, "cursor=earlier")
        XCTAssertEqual(chat.messages.map(\.id), ["p", "u", "a"])
        XCTAssertEqual(chat.readingAnchor?.message, "a")
        XCTAssertEqual(chat.readingAnchor?.relativeTop, 9)
        await chat.refresh()
        XCTAssertEqual(chat.messages.map(\.id), ["b"])
        XCTAssertEqual(chat.readingGeneration, generation)
        XCTAssertNil(chat.readingAnchor, "被整页替换移除的消息不能继续充当锚点")
        chat.rememberReadingOffset(37, for: "b", generation: generation, relativeTop: -21)
        check(chat, offset: 37, message: "b", top: -21)
        chat.rememberReadingOffset(94, for: "a", generation: generation, relativeTop: 9)
        check(chat, offset: 37, message: "b", top: -21)
        chat.rememberReadingOffset(nil, for: "a", generation: generation)
        check(chat, offset: 37, message: "b", top: -21)
        XCTAssertEqual(remote.operations, initial + ["listAgentSessionMessages", "listAgentSessionMessages"])
        XCTAssertTrue(remote.exchanges.isEmpty)
    }
}

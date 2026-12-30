@testable import AgentCore
import CouliNetwork
import Foundation
import XCTest

/// 切换标签复用同一对话。服务端恢复历史时可能再次给出原来的 message_id。
@MainActor
final class AgentReadingPositionTests: XCTestCase {
    private let enabled = AgentAvailability(config: """
    {"agent":{"enabled":true},"features":{"flags":{"agent.entry.visible":true}},
     "legal":{"ai_third_party":{"version":5}}}
    """)
    private let initial = ["getCurrentAgentSession", "listAgentSessionMessages"]

    private func ok(_ data: String = "{}") -> ApiResult {
        .success(data: Data(data.utf8), traceId: nil, idempotencyKey: nil)
    }

    private var history: [ApiResult] {
        [
            ok(#"{"session":{"session_id":"s"}}"#),
            ok("""
            {"items":[{"message_id":"u","role":"user","text":"本地问题"},
                      {"message_id":"a","role":"assistant","text":"本地回答"}],"expired":false}
            """),
        ]
    }

    private func opened(_ remote: FakeAgent) async -> AgentChatController {
        remote.answers = history
        let chat = AgentChatController(remote: remote, availability: enabled)
        let before = chat.readingGeneration
        await chat.open()
        XCTAssertEqual(chat.messages.map(\.id), ["u", "a"])
        XCTAssertEqual(chat.readingGeneration, before)
        XCTAssertNil(chat.readingOffset)
        XCTAssertEqual(remote.operations, initial)
        return chat
    }

    func testOnlyFiniteCurrentOffsetsAreRememberedAndTopDiffersFromFollowing() async {
        let remote = FakeAgent()
        let chat = await opened(remote)
        let generation = chat.readingGeneration
        chat.rememberReadingOffset(0, for: "u", generation: generation)
        XCTAssertEqual(chat.readingOffset, 0, "读到顶部时仍在回看")
        chat.rememberReadingOffset(148.375, for: "a", generation: generation)
        let rejected: [CGFloat] = [.nan, .infinity, -.infinity, -0.01]
        for invalid in rejected {
            chat.rememberReadingOffset(invalid, for: "a", generation: generation)
            XCTAssertEqual(chat.readingOffset, 148.375)
        }
        chat.rememberReadingOffset(9, for: "absent", generation: generation)
        XCTAssertEqual(chat.readingOffset, 148.375)
        chat.rememberReadingOffset(nil, for: "absent", generation: generation)
        await chat.open()
        XCTAssertEqual(chat.readingOffset, 148.375)
        XCTAssertEqual(chat.readingGeneration, generation)
        chat.rememberReadingOffset(nil, for: "a", generation: generation)
        XCTAssertNil(chat.readingOffset)
        XCTAssertEqual(remote.operations, initial)
        XCTAssertTrue(remote.exchanges.isEmpty)
    }

    func testNewConversationRejectsOldScrollEvenBeforeAnyFurtherMessage() async {
        let remote = FakeAgent()
        let chat = await opened(remote)
        let old = chat.readingGeneration
        chat.rememberReadingOffset(45, for: "a", generation: old)
        XCTAssertEqual(chat.readingOffset, 45)
        chat.newConversation()
        XCTAssertNotEqual(chat.readingGeneration, old)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertNil(chat.readingOffset)
        chat.rememberReadingOffset(81, for: "a", generation: old)
        XCTAssertNil(chat.readingOffset)
        chat.rememberReadingOffset(45, for: "a", generation: chat.readingGeneration)
        await chat.open()
        XCTAssertNil(chat.readingOffset)
        XCTAssertEqual(remote.operations, initial)
        XCTAssertTrue(remote.exchanges.isEmpty)
    }

    func testReconsentReloadsSameMessageIDsButOldPageCannotSetOrClearNewOffset() async {
        let remote = FakeAgent()
        let chat = await opened(remote)
        let old = chat.readingGeneration
        chat.rememberReadingOffset(90, for: "a", generation: old)
        XCTAssertEqual(chat.readingOffset, 90)
        chat.consentWithdrawn()
        let renewed = chat.readingGeneration
        XCTAssertNotEqual(renewed, old)
        XCTAssertNil(chat.readingOffset)
        XCTAssertTrue(chat.messages.isEmpty && chat.consentDeclined)
        await chat.open()
        XCTAssertEqual(remote.operations, initial, "用户未重新同意时不得读历史")
        remote.answers = [ok()] + history
        chat.askConsentAgain()
        XCTAssertTrue(chat.needsConsent)
        await chat.answerConsent(true)
        XCTAssertEqual(chat.readingGeneration, renewed)
        XCTAssertEqual(chat.messages.map(\.id), ["u", "a"])
        XCTAssertNil(chat.readingOffset)
        chat.rememberReadingOffset(92, for: "a", generation: old)
        XCTAssertNil(chat.readingOffset)
        chat.rememberReadingOffset(18, for: "a", generation: renewed)
        XCTAssertEqual(chat.readingOffset, 18)
        chat.rememberReadingOffset(nil, for: "a", generation: old)
        XCTAssertEqual(chat.readingOffset, 18, "旧页迟到的回底不能清除新位置")
        chat.rememberReadingOffset(5, for: "u", generation: old)
        XCTAssertEqual(chat.readingOffset, 18)
        XCTAssertEqual(remote.operations, initial + ["recordConsent"] + initial)
        XCTAssertTrue(remote.exchanges.isEmpty)
    }

    func testOrdinaryStreamDoesNotRetireReadingGenerationOrRepeatSendOnReopen() async {
        let remote = FakeAgent()
        let chat = await opened(remote)
        let generation = chat.readingGeneration
        func frame(_ id: Int, _ name: String, _ data: String) -> AgentDelivery {
            .frame(AgentFrame(id: id, event: name, data: Data(data.utf8)))
        }
        remote.turns = [[
            frame(1, "meta", """
            {"session_id":"s","run_id":"r","message_id":"a2","prompt_version":"1","model_label":"m","ai_label":"AI"}
            """),
            frame(2, "text.delta", #"{"seq":2,"delta":"追加回答"}"#),
            frame(3, "done", #"{"finish_reason":"stop","quota_left":2}"#),
        ]]
        await chat.submit("追加问题")
        XCTAssertEqual(chat.messages.last?.id, "a2")
        XCTAssertEqual(chat.messages.last?.text, "追加回答")
        XCTAssertEqual(chat.readingGeneration, generation)
        chat.rememberReadingOffset(27, for: "a2", generation: generation)
        await chat.open()
        XCTAssertEqual(chat.readingOffset, 27)
        XCTAssertEqual(remote.operations, initial)
        XCTAssertEqual(remote.exchanges.map(\.0), ["s"])
    }

    func testReplacedHistoryRejectsDepartedMessageEvenWithinSameGeneration() async {
        let remote = FakeAgent()
        let chat = await opened(remote)
        let generation = chat.readingGeneration
        remote.answers = [ok(#"{"items":[{"message_id":"b","role":"assistant","text":"更新"}],"expired":false}"#)]
        await chat.refresh()
        XCTAssertEqual(chat.messages.map(\.id), ["b"])
        XCTAssertEqual(chat.readingGeneration, generation)
        chat.rememberReadingOffset(60, for: "b", generation: generation)
        chat.rememberReadingOffset(39, for: "a", generation: generation)
        XCTAssertEqual(chat.readingOffset, 60)
        chat.rememberReadingOffset(nil, for: "a", generation: generation)
        XCTAssertEqual(chat.readingOffset, 60)
        XCTAssertEqual(remote.operations, initial + ["listAgentSessionMessages"])
        XCTAssertTrue(remote.exchanges.isEmpty)
    }

    func testInvalidationDuringRefreshPreventsLateHistoryAndGeometryFromReappearing() async {
        let remote = FakeAgent()
        let chat = await opened(remote)
        let old = chat.readingGeneration
        chat.rememberReadingOffset(91, for: "a", generation: old)
        XCTAssertEqual(chat.readingOffset, 91)
        remote.holdHistory = true
        remote.answers = Array(history.suffix(1))
        let pending = Task { await chat.refresh() }
        for _ in 0..<500 where remote.waitingForHistory == nil {
            await Task.yield()
        }
        remote.holdHistory = false
        XCTAssertNotNil(remote.waitingForHistory)
        chat.invalidate()
        XCTAssertNotEqual(chat.readingGeneration, old)
        XCTAssertNil(chat.readingOffset)
        XCTAssertTrue(chat.messages.isEmpty)
        remote.waitingForHistory?.resume()
        await pending.value
        chat.rememberReadingOffset(130, for: "a", generation: old)
        await chat.open()
        XCTAssertNil(chat.readingOffset)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertEqual(remote.operations, initial + ["listAgentSessionMessages"])
        XCTAssertTrue(remote.exchanges.isEmpty)
    }
}

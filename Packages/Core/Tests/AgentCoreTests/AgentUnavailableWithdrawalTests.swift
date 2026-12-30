@testable import AgentCore
import CouliNetwork
import Foundation
import XCTest

/// BR-AI-13、BR-ID-14。隐私中心先查到可撤回，助手随后加载更早消息时才遇到 30501。
/// 两个请求分开控制，不把隐私中心自己收到 30501 时本应隐藏的入口强行打开。
@MainActor
final class AgentUnavailableWithdrawalTests: XCTestCase {
    private let owner = RequestOwnership(account: "local-a", generation: 1, epoch: 1)
    private let enabled = AgentAvailability(config: """
    {"agent":{"enabled":true},"features":{"flags":{"agent.entry.visible":true}},
     "legal":{"ai_third_party":{"version":5}}}
    """)
    private let history = FakeAgent()
    private let privacy = FakeAgent()
    private var receipts: [RequestOwnership] = []

    private func ok(_ text: String = "{}") -> ApiResult {
        .success(data: Data(text.utf8), traceId: nil, idempotencyKey: nil)
    }

    private func frame(_ id: Int, _ event: String, _ data: String) -> AgentDelivery {
        .frame(AgentFrame(id: id, event: event, data: Data(data.utf8)))
    }

    private func reading() async -> AgentChatController {
        history.answers = [
            ok(#"{"session":{"session_id":"s"}}"#),
            ok("""
            {"expired":false,"next_cursor":"before","items":[
            {"message_id":"u","role":"user","text":"旧问题"},{"message_id":"a","role":"assistant","text":"旧回答"}]}
            """),
            .failure(code: 30501, msg: "", data: nil, traceId: nil,
                     effect: ErrorEffect(code: 30501, kind: .pageAction), idempotencyKey: nil),
        ]
        history.turns = [[
            frame(1, "meta", """
            {"session_id":"s","run_id":"r","message_id":"a2","prompt_version":"1","model_label":"m","ai_label":"AI"}
            """),
            frame(2, "tool.status", #"{"seq":2,"tool":"search_products","phase":"start","display_text":"查询中"}"#),
            frame(3, "tool.status", #"{"seq":3,"tool":"search_products","phase":"end","display_text":"已查完"}"#),
            frame(4, "text.delta", #"{"seq":4,"delta":"本机回答"}"#),
            frame(5, "done", #"{"finish_reason":"stop","quota_left":3}"#),
        ]]
        let chat = AgentChatController(remote: history, availability: enabled)
        await chat.open()
        chat.rememberReadingOffset(103, for: "a", generation: chat.readingGeneration, relativeTop: -9)
        await chat.submit("继续比较")
        chat.draft = "尚未发送"
        XCTAssertEqual(chat.messages.last?.text, "本机回答")
        XCTAssertEqual(chat.earlier, "before")
        XCTAssertEqual(chat.readingOffset, 103)
        XCTAssertEqual(chat.readingAnchor?.message, "a")
        XCTAssertEqual(chat.readingAnchor?.relativeTop, -9)
        XCTAssertEqual(chat.deferredToolStatus, "已查完")
        XCTAssertFalse(chat.unavailable)
        return chat
    }

    private func pendingWithdrawal(
        _ chat: AgentChatController
    ) async throws -> (AgentConsentWithdrawal, Task<Void, Never>) {
        let expected = owner
        let row = AgentConsentWithdrawal { [weak self] captured in
            self?.receipts.append(captured)
            guard captured == expected else { return }
            chat.consentWithdrawn()
        }
        privacy.answers = [ok(#"{"session":{"session_id":"s"}}"#), ok()]
        privacy.holdConsent = true
        await row.refresh(remote: privacy, owner: owner, availability: enabled)
        XCTAssertTrue(row.visible)
        row.ask()
        let task = try XCTUnwrap(row.confirm(row.confirmationID))
        for _ in 0..<500 where privacy.waitingForConsent == nil {
            await Task.yield()
        }
        privacy.holdConsent = false
        XCTAssertNotNil(privacy.waitingForConsent, "先等撤回请求真实发出，再改变页面状态")
        XCTAssertEqual(privacy.operations, ["getCurrentAgentSession", "recordConsent"])
        XCTAssertTrue(row.busy)
        return (row, task)
    }

    private func rejectOlderPage(_ chat: AgentChatController) async {
        await chat.refresh(older: true)
        XCTAssertEqual(history.calls.last?.query, "cursor=before")
        XCTAssertTrue(chat.unavailable)
        XCTAssertFalse(chat.needsConsent)
    }

    private func checkCleared(_ chat: AgentChatController, old: UUID) async {
        XCTAssertEqual(receipts, [owner], "同主体撤回成功回调只应交付一次")
        XCTAssertNotEqual(chat.readingGeneration, old)
        XCTAssertTrue(chat.messages.isEmpty && chat.draft.isEmpty)
        XCTAssertNil(chat.readingAnchor)
        XCTAssertNil(chat.readingOffset)
        XCTAssertNil(chat.deferredToolStatus)
        XCTAssertNil(chat.toolStatus)
        XCTAssertNil(chat.earlier)
        XCTAssertNil(chat.session)
        XCTAssertFalse(chat.sending || chat.busy || chat.needsConsent)
        chat.rememberReadingOffset(120, for: "a", generation: old, relativeTop: -26)
        await chat.open()
        XCTAssertNil(chat.readingAnchor)
        XCTAssertNil(chat.readingOffset)
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertEqual(history.operations, ["getCurrentAgentSession", "listAgentSessionMessages",
                                            "listAgentSessionMessages"])
        XCTAssertEqual(history.exchanges.map(\.0), ["s"])
        XCTAssertEqual(privacy.operations, ["getCurrentAgentSession", "recordConsent"])
        XCTAssertTrue(privacy.exchanges.isEmpty)
    }

    func testConfirmedWithdrawalAfterOlderPage30501ClearsConversationAndKeepsUnavailable() async throws {
        let chat = await reading()
        let old = chat.readingGeneration
        let (row, sent) = try await pendingWithdrawal(chat)
        await rejectOlderPage(chat)
        privacy.waitingForConsent?.resume()
        await sent.value
        XCTAssertEqual(row.outcome, .done)
        XCTAssertFalse(row.visible)
        XCTAssertTrue(chat.unavailable)
        chat.askConsentAgain()
        await checkCleared(chat, old: old)
        XCTAssertTrue(chat.unavailable)
    }

    func testLateSuccessAfterWithdrawalRowResetStillClearsSameUnavailableConversation() async throws {
        let chat = await reading()
        let old = chat.readingGeneration
        let (row, sent) = try await pendingWithdrawal(chat)
        await rejectOlderPage(chat)
        row.reset()
        XCTAssertFalse(row.visible || row.busy)
        privacy.waitingForConsent?.resume()
        await sent.value
        XCTAssertNil(row.outcome)
        XCTAssertFalse(row.visible)
        XCTAssertTrue(chat.unavailable)
        await checkCleared(chat, old: old)
        XCTAssertTrue(chat.unavailable)
    }

    func testOlderPage30501ArrivingAfterWithdrawalCannotReplaceConsentExplanation() async throws {
        let chat = await reading()
        let old = chat.readingGeneration
        let (row, sent) = try await pendingWithdrawal(chat)
        history.holdHistory = true
        let pending = Task { await chat.refresh(older: true) }
        for _ in 0..<500 where history.waitingForHistory == nil {
            await Task.yield()
        }
        history.holdHistory = false
        XCTAssertNotNil(history.waitingForHistory)
        XCTAssertEqual(history.calls.last?.query, "cursor=before")
        privacy.waitingForConsent?.resume()
        await sent.value
        XCTAssertEqual(row.outcome, .done)
        XCTAssertTrue(chat.consentDeclined)
        let cleared = chat.readingGeneration
        history.waitingForHistory?.resume()
        await pending.value
        XCTAssertEqual(chat.readingGeneration, cleared)
        XCTAssertFalse(chat.unavailable, "旧请求已作废，不得覆盖撤回后的说明页")
        XCTAssertTrue(chat.consentDeclined)
        await checkCleared(chat, old: old)
    }

    func testLateConfirmationDoesNotResetAnAlreadyInvalidatedControllerAgain() async throws {
        let chat = await reading()
        let old = chat.readingGeneration
        let (row, sent) = try await pendingWithdrawal(chat)
        await rejectOlderPage(chat)
        chat.invalidate()
        let retired = chat.readingGeneration
        row.reset()
        privacy.waitingForConsent?.resume()
        await sent.value
        XCTAssertEqual(chat.readingGeneration, retired)
        await checkCleared(chat, old: old)
    }
}

@testable import AgentCore
import CouliNetwork
import Foundation
import XCTest

@MainActor
final class AgentConsentWithdrawalTests: XCTestCase {
    private let enabled = AgentAvailability(config: """
    {"agent":{"enabled":true},"features":{"flags":{"agent.entry.visible":true}},
     "legal":{"ai_third_party":{"version":5}}}
    """)
    private let owner = RequestOwnership(account: nil, generation: 1, epoch: 1)

    private func ok(_ data: String = "{}") -> ApiResult {
        .success(data: Data(data.utf8), traceId: nil, idempotencyKey: nil)
    }

    private func failure(_ code: Int, _ kind: ErrorEffectKind, disable: Int64? = nil) -> ApiResult {
        .failure(code: code, msg: "", data: Data(#"{"consent_type":"ai_third_party"}"#.utf8), traceId: nil,
                 effect: ErrorEffect(code: code, kind: kind, disableMillis: disable), idempotencyKey: nil)
    }

    // #24 test-change：系统确认框捕获本次编号，校验迟到的确认、取消和重复触发。
    func testStaleAlertCannotConsumeNewConsentOrCancelCommittedWithdrawal() async throws {
        let remote = FakeAgent()
        remote.answers = [ok(), ok(), ok()]
        let row = AgentConsentWithdrawal { _ in }
        await row.refresh(remote: remote, owner: owner, availability: enabled)
        row.ask()
        let old = try XCTUnwrap(row.confirmationID)
        row.ask()
        XCTAssertEqual(old, row.confirmationID)
        let next = RequestOwnership(account: nil, generation: 2, epoch: 1)
        await row.refresh(remote: remote, owner: next, availability: enabled)
        row.ask()
        let current = try XCTUnwrap(row.confirmationID)
        XCTAssertNotEqual(current, old)
        row.cancel(old)
        XCTAssertNil(row.confirm(old))
        XCTAssertEqual(row.confirmationID, current)
        let sent = try XCTUnwrap(row.confirm(current))
        row.cancel(current)
        XCTAssertNil(row.confirm(current))
        await sent.value
        XCTAssertEqual(remote.operations, ["getCurrentAgentSession", "getCurrentAgentSession", "recordConsent"])
        XCTAssertEqual(row.outcome, .done)
    }

    func testChangedSessionBeforeTaskStartSendsNothing() async throws {
        let remote = FakeAgent()
        remote.answers = [ok()]
        let row = AgentConsentWithdrawal { _ in XCTFail("身份变化不得清对话") }
        await row.refresh(remote: remote, owner: owner, availability: enabled)
        row.ask()
        let held = try XCTUnwrap(row.confirm(row.confirmationID))
        row.reset()
        await held.value
        XCTAssertEqual(remote.operations, ["getCurrentAgentSession"])
        XCTAssertFalse(row.busy)
        XCTAssertNil(row.outcome)
    }

    func testRowShowsOnlyAfterConsentAndNeverAsksServerWhenAssistantIsClosed() async {
        for (answer, visible) in [(ok(#"{"session":null}"#), true), (failure(10004, .consent), false),
                                  (failure(30501, .pageAction), false), (.localReject(reason: "offline"), true)] {
            let remote = FakeAgent()
            remote.answers = [answer]
            let row = AgentConsentWithdrawal { _ in }
            await row.refresh(remote: remote, owner: owner, availability: enabled)
            XCTAssertEqual(row.visible, visible)
            XCTAssertEqual(remote.operations, ["getCurrentAgentSession"])
        }
        let remote = FakeAgent()
        let row = AgentConsentWithdrawal { _ in }
        await row.refresh(remote: remote, owner: owner, availability: AgentAvailability(config: "{}"))
        XCTAssertFalse(row.visible)
        XCTAssertTrue(remote.calls.isEmpty)
    }

    func testCancelSendsNothingAndConfirmRecordsOneWithdrawal() async throws {
        let remote = FakeAgent()
        remote.answers = [ok(), ok()]
        var cleared: [RequestOwnership] = []
        let row = AgentConsentWithdrawal { cleared.append($0) }
        await row.refresh(remote: remote, owner: owner, availability: enabled)
        await row.confirm(row.confirmationID)?.value
        XCTAssertEqual(remote.calls.count, 1, "没出确认框不能撤回")
        row.ask()
        XCTAssertTrue(row.confirming)
        row.cancel(try XCTUnwrap(row.confirmationID))
        await row.confirm(row.confirmationID)?.value
        XCTAssertEqual(remote.calls.count, 1)
        row.ask()
        await row.confirm(row.confirmationID)?.value
        await row.confirm(row.confirmationID)?.value
        XCTAssertEqual(remote.operations, ["getCurrentAgentSession", "recordConsent"])
        let sent = try XCTUnwrap(remote.calls.last?.body)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: Any])
        XCTAssertEqual(body["type"] as? String, "ai_third_party")
        XCTAssertEqual(body["version"] as? Int, 5)
        XCTAssertEqual(body["accepted"] as? Bool, false)
        XCTAssertEqual(body["channel"] as? String, "privacy_center")
        XCTAssertEqual(cleared, [owner])
        XCTAssertFalse(row.visible)
        XCTAssertEqual(row.outcome, .done)
    }

    func testFailureKeepsTheConversationAndLetsTheUserRetry() async {
        let remote = FakeAgent()
        remote.answers = [ok(), failure(50001, .genericError), failure(42901, .disableWithToast, disable: 60000)]
        let row = AgentConsentWithdrawal { _ in XCTFail("没撤回成功不能清对话") }
        await row.refresh(remote: remote, owner: owner, availability: enabled)
        row.ask()
        await row.confirm(row.confirmationID)?.value
        XCTAssertEqual(row.outcome, .failed)
        XCTAssertTrue(row.visible)
        row.ask()
        await row.confirm(row.confirmationID)?.value
        XCTAssertEqual(row.outcome, .limited)
        row.ask()
        XCTAssertFalse(row.confirming, "限流期间不能再点")
    }

    /// 10004 也用于隐私协议要重新同意：那时 AI 同意可能还有效，入口不能收起。
    func testPrivacyReconsentDoesNotHideTheRow() async {
        let remote = FakeAgent()
        remote.answers = [.failure(
            code: 10004, msg: "", data: Data(#"{"consent_type":"privacy"}"#.utf8), traceId: nil,
            effect: ErrorEffect(code: 10004, kind: .consent), idempotencyKey: nil
        )]
        let row = AgentConsentWithdrawal { _ in }
        await row.refresh(remote: remote, owner: owner, availability: enabled)
        XCTAssertTrue(row.visible)
    }

    /// 撤回还在路上时 AI 助手被关、版本变了或换了账号：没撤回成也要提示，不能悄悄收起入口。
    func testFailureIsReportedEvenWhenTheRowWasDiscardedMeanwhile() async {
        let next = RequestOwnership(account: nil, generation: 2, epoch: 1)
        for (current, access) in [(owner, AgentAvailability(config: "{}")), (next, enabled)] {
            let remote = FakeAgent()
            remote.answers = [ok(), failure(50001, .genericError)]
            remote.holdConsent = true
            let row = AgentConsentWithdrawal { _ in XCTFail("没撤回成功不能清对话") }
            await row.refresh(remote: remote, owner: owner, availability: enabled)
            row.ask()
            let sending = Task { await row.confirm(row.confirmationID)?.value }
            while remote.waitingForConsent == nil {
                await Task.yield()
            }
            row.discardIfChanged(current, availability: access)
            XCTAssertNil(row.outcome)
            remote.waitingForConsent?.resume()
            await sending.value
            XCTAssertEqual(row.outcome, .failed)
            XCTAssertFalse(row.visible)
            XCTAssertFalse(row.busy)
        }
    }

    /// 等结果时入口因配置变化又查了一次、显示了出来：撤回成功后要收起。
    func testLateSuccessHidesTheRowThatCameBack() async {
        let remote = FakeAgent()
        remote.answers = [ok(), ok(), ok()]
        remote.holdConsent = true
        var cleared = 0
        let row = AgentConsentWithdrawal { _ in cleared += 1 }
        await row.refresh(remote: remote, owner: owner, availability: enabled)
        row.ask()
        let sending = Task { await row.confirm(row.confirmationID)?.value }
        while remote.waitingForConsent == nil {
            await Task.yield()
        }
        row.discardIfChanged(owner, availability: AgentAvailability(config: "{}"))
        await row.refresh(remote: remote, owner: owner, availability: enabled)
        XCTAssertTrue(row.visible)
        remote.waitingForConsent?.resume()
        await sending.value
        XCTAssertFalse(row.visible)
        XCTAssertEqual(cleared, 1)
    }

    func testIdentityOrVersionChangeClosesTheDialog() async {
        let next = RequestOwnership(account: nil, generation: 2, epoch: 1)
        let renewed = AgentAvailability(config: """
        {"agent":{"enabled":true},"features":{"flags":{"agent.entry.visible":true}},
         "legal":{"ai_third_party":{"version":6}}}
        """)
        for (owner, access) in [(next, enabled), (owner, renewed), (owner, AgentAvailability(config: "{}"))] {
            let remote = FakeAgent()
            remote.answers = [ok()]
            let row = AgentConsentWithdrawal { _ in }
            await row.refresh(remote: remote, owner: self.owner, availability: enabled)
            row.ask()
            row.discardIfChanged(self.owner, availability: enabled)
            XCTAssertTrue(row.confirming)
            row.discardIfChanged(owner, availability: access)
            XCTAssertFalse(row.confirming)
            XCTAssertFalse(row.visible)
            await row.confirm(row.confirmationID)?.value
            XCTAssertEqual(remote.calls.count, 1)
        }
    }

    func testWithdrawalClearsTheChatAndAgreeingAgainRestoresHistory() async {
        let session = #"{"session":{"session_id":"s"}}"#
        let history = #"{"expired":false,"items":[{"message_id":"u","role":"user","text":"耳机"}]}"#
        let remote = FakeAgent()
        remote.answers = [ok(session), ok(history), ok(), ok(session), ok(history)]
        let chat = AgentChatController(remote: remote, availability: enabled)
        await chat.open()
        XCTAssertEqual(chat.messages.count, 1)
        chat.draft = "没发出的字"
        chat.consentWithdrawn()
        XCTAssertTrue(chat.messages.isEmpty)
        XCTAssertTrue(chat.draft.isEmpty)
        XCTAssertTrue(chat.consentDeclined)
        await chat.open()
        XCTAssertEqual(remote.calls.count, 2, "撤回后不再请求 AI 接口")
        XCTAssertFalse(chat.needsConsent, "撤回后不自动弹同意")
        chat.askConsentAgain()
        await chat.answerConsent(true)
        XCTAssertFalse(chat.consentDeclined)
        XCTAssertEqual(chat.messages.count, 1, "重新同意后恢复未过期的对话")
        XCTAssertTrue(remote.exchanges.isEmpty)
    }
}

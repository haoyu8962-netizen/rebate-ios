@testable import AgentCore
import CouliNetwork
import Foundation
import XCTest

/// 【暂不使用】向服务端记一条 accepted=false（BR-AI-13）。
@MainActor
final class AgentConsentDeclineTests: XCTestCase {
    private let enabled = AgentAvailability(config:
        """
        {"agent":{"enabled":true,"whitelist_only":false},
         "features":{"flags":{"agent.entry.visible":true}},
         "legal":{"ai_third_party":{"version":5}}}
        """)
    private let refused = ApiResult.failure(
        code: 10004, msg: "", data: Data(#"{"consent_type":"ai_third_party"}"#.utf8),
        traceId: nil, effect: ErrorEffect(code: 10004, kind: .consent), idempotencyKey: nil
    )
    private let offline = ApiResult.localReject(reason: "offline")
    private func ok(_ data: String = "{}") -> ApiResult {
        .success(data: Data(data.utf8), traceId: nil, idempotencyKey: nil)
    }

    /// 已经打开页面、弹出同意的对话。
    private func asked(_ later: [ApiResult]) async -> (AgentChatController, FakeAgent) {
        let remote = FakeAgent()
        remote.answers = [refused] + later
        let chat = AgentChatController(remote: remote, availability: enabled)
        await chat.open()
        XCTAssertTrue(chat.needsConsent)
        return (chat, remote)
    }

    private func records(_ remote: FakeAgent) throws -> [[String: Any]] {
        try remote.calls.filter { $0.operationId == "recordConsent" }.map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(($0.body ?? "").utf8)) as? [String: Any])
        }
    }

    private func settle(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() {
            await Task.yield()
        }
    }

    func testDeclineRecordsRefusalOnce() async throws {
        let (chat, remote) = await asked([ok()])
        await chat.answerConsent(false)
        await chat.answerConsent(false)
        await chat.declining?.value
        let sent = try records(remote)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?["accepted"] as? Bool, false)
        XCTAssertEqual(sent.first?["type"] as? String, "ai_third_party")
        XCTAssertEqual(sent.first?["version"] as? Int, 5)
        XCTAssertEqual(sent.first?["channel"] as? String, "agent_sheet")
        XCTAssertNotNil(sent.first?["client_at"] as? String)
        XCTAssertTrue(chat.consentDeclined && !chat.busy)
    }

    func testFailedRecordStaysQuietAndStillBlocks() async {
        let (chat, remote) = await asked([offline])
        await chat.answerConsent(false)
        await chat.declining?.value
        XCTAssertNil(chat.problem)
        XCTAssertTrue(chat.consentDeclined && !chat.busy)
        await chat.submit("耳机")
        XCTAssertTrue(remote.exchanges.isEmpty)
    }

    func testAgreeingRightAfterWaitsForTheRefusal() async throws {
        let (chat, remote) = await asked([ok(), ok(), ok(#"{"session":null}"#)])
        remote.holdConsent = true
        await chat.answerConsent(false)
        await settle { remote.waitingForConsent != nil }
        chat.askConsentAgain()
        XCTAssertTrue(chat.needsConsent, "记录还在路上也能马上重新同意")
        let agreeing = Task { await chat.answerConsent(true) }
        await settle { chat.busy }
        for _ in 0..<50 {
            await Task.yield()
        }
        XCTAssertEqual(try records(remote).count, 1, "前一条没送完，同意不能先到")
        remote.holdConsent = false
        remote.waitingForConsent?.resume()
        await agreeing.value
        XCTAssertEqual(try records(remote).map { $0["accepted"] as? Bool }, [false, true])
        XCTAssertFalse(chat.consentDeclined || chat.busy)
    }

    func testInvalidatedWhileWaitingNeverSendsTheAgreement() async throws {
        let (chat, remote) = await asked([ok(), ok()])
        remote.holdConsent = true
        await chat.answerConsent(false)
        await settle { remote.waitingForConsent != nil }
        chat.askConsentAgain()
        let agreeing = Task { await chat.answerConsent(true) }
        await settle { chat.busy }
        chat.invalidate()
        remote.holdConsent = false
        remote.waitingForConsent?.resume()
        await agreeing.value
        XCTAssertEqual(try records(remote).map { $0["accepted"] as? Bool }, [false])
    }

    func testLeavingWithoutChoosingRecordsNothing() async throws {
        let (chat, remote) = await asked([])
        chat.dismissConsent()
        XCTAssertNil(chat.declining)
        XCTAssertTrue(chat.consentDeclined && !chat.needsConsent)
        XCTAssertTrue(try records(remote).isEmpty)
    }
}

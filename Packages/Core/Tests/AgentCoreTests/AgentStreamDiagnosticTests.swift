@testable import AgentCore
import CouliNetwork
import Foundation
import XCTest

@MainActor
final class AgentStreamDiagnosticTests: XCTestCase {
    private let access = AgentAvailability(config: """
    {"agent":{"enabled":true,"whitelist_only":false},"features":{"flags":{"agent.entry.visible":true}}}
    """)
    private let run = "019a0000-0000-7000-8000-000000000001"
    private let message = "019a0000-0000-7000-8000-000000000002"
    private let secret = "not-in-diagnostics"
    private var meta: String {
        #"""
        {"session_id":"s","message_id":"\#(message)","run_id":"\#(run)",
         "ai_label":"AI","model_label":"model","prompt_version":"1"}
        """#.replacingOccurrences(of: "\n", with: "")
    }

    private func ok(_ text: String) -> ApiResult {
        .success(data: Data(text.utf8), traceId: nil, idempotencyKey: nil)
    }

    private func frame(_ id: Int, _ name: String, _ body: String) -> AgentDelivery {
        .frame(AgentFrame(id: id, event: name, data: Data(body.utf8)))
    }

    private var done: String {
        #"{"finish_reason":"stop","quota_left":1}"#
    }

    private func runStream(
        _ events: [AgentDelivery], withMeta: Bool = true
    ) async -> (AgentChatController, [AgentStreamDiagnostic]) {
        let remote = FakeAgent()
        remote.answers = [ok(#"{"session_id":"s"}"#), ok(#"{"items":[],"expired":false}"#)]
        remote.turns = [(withMeta ? [frame(1, "meta", meta)] : []) + events]
        let chat = AgentChatController(remote: remote, availability: access)
        var reports: [AgentStreamDiagnostic] = []
        chat.onStreamDiagnostic = { reports.append($0) }
        await chat.submit(secret)
        XCTAssertFalse(String(describing: reports).contains(secret))
        return (chat, reports)
    }

    func testUnknownEventIsReportedOncePerNameAndContentContinues() async {
        let future = String(repeating: "x", count: 90)
        let (chat, events) = await runStream([
            frame(2, future, secret), frame(3, future, secret), frame(4, "future.kind", secret),
            frame(5, "https://example.com/" + secret, secret),
            frame(6, "text.delta", #"{"seq":6,"delta":"ok"}"#), frame(7, "done", done),
        ])
        XCTAssertEqual(chat.messages.last?.text, "ok")
        XCTAssertEqual(events.map(\.issue), [
            .unknownEvent(String(future.prefix(64))), .unknownEvent("future.kind"), .unknownEvent("unknown"),
        ])
        XCTAssertTrue(events.allSatisfy { $0.runID == run && $0.messageID == message })
    }

    func testSequenceGapIsNumericAndDuplicatesAreIgnored() async {
        for kind in ["text.delta", "tool.status", "card"] {
            for number in [2, 5] {
                let (_, reports) = await runStream([
                    frame(1, "meta", meta),
                    frame(number, kind, #"{"seq":5,"delta":"\#(secret)"}"#),
                ])
                XCTAssertEqual(reports.map(\.issue), [.sequenceGap(expected: 2, received: 5)])
            }
        }
        let (_, duplicate) = await runStream([
            frame(2, "text.delta", #"{"seq":2,"delta":"a"}"#),
            frame(2, "text.delta", #"{"seq":2,"delta":"b"}"#),
            frame(3, "done", done),
        ])
        XCTAssertTrue(duplicate.isEmpty)
    }

    func testContentLimitsIdentifyReasonWithoutFrameBody() async {
        let cards = (2...14).map {
            frame($0, "card", #"""
            {"seq":\#($0),"card_id":"c\#($0)","type":"new","schema_version":1,"data":{},
             "fallback_text":"\#(secret)"}
            """#)
        }
        let frames = (2...402).map { frame($0, "suggestions", #"{"items":[]}"#) }
        let text = [frame(2, "text.delta", #"{"seq":2,"delta":"\#(String(repeating: "x", count: 20_001))"}"#)]
        for (data, limit) in [(cards, AgentStreamDiagnostic.Limit.cards), (frames, .frames), (text, .text)] {
            let (chat, events) = await runStream(data)
            XCTAssertEqual(chat.problem, "agent.limited")
            XCTAssertEqual(events.map(\.issue), [.limit(limit)])
        }
    }

    func testValidFramesInSameChunkPrecedeOversizeAndKeepTheirOwnRun() async throws {
        let header = "id: 1\nevent: meta\ndata: \(meta)\n\n"
        let delta = "id: 2\nevent: text.delta\ndata: {\"seq\":2,\"delta\":\"ok\"}\n\n"
        let end = "id: 3\nevent: card\ndata: " + String(repeating: "x", count: 65_537)
        let receiver = AgentFrameReceiver()
        let batch = try XCTUnwrap(receiver.read(Data((header + delta + end).utf8)))
        XCTAssertEqual(batch.count, 3)
        XCTAssertFalse(receiver.active)
        XCTAssertNil(receiver.read(Data("\n\n".utf8)))
        let (chat, reports) = await runStream(batch, withMeta: false)
        XCTAssertEqual(chat.messages.last?.text, "ok")
        XCTAssertEqual(reports, [AgentStreamDiagnostic(runID: run, messageID: message, issue: .frameTooLarge)])
    }

    func testExactFrameSizeSplitAcrossChunksAndMultilineBoundary() throws {
        let receiver = AgentFrameReceiver()
        let start = "id: 1\nevent: meta\ndata: " + String(repeating: "x", count: 65_534)
        XCTAssertTrue(try XCTUnwrap(receiver.read(Data(start.utf8))).isEmpty)
        let events = try XCTUnwrap(receiver.read(Data("\ndata: y\n\n".utf8)))
        guard case let .frame(frame) = events.first else { return XCTFail("64 KiB 的合法帧不应被截断") }
        XCTAssertEqual(frame.data.count, 65_536)
        let oversized = AgentFrameReceiver()
        let second = try XCTUnwrap(oversized.read(Data((start + "\ndata: yz").utf8)))
        guard case .tooLarge = second.last else { return XCTFail("越界时立即停止，不等换行") }
    }

    func testPreMetaOversizeOmitsIdentifiersAndMalformedIsSeparate() async {
        let (_, issues) = await runStream([.tooLarge], withMeta: false)
        XCTAssertEqual(issues, [AgentStreamDiagnostic(runID: nil, messageID: nil, issue: .frameTooLarge)])
        let (_, malformed) = await runStream([.malformed], withMeta: false)
        XCTAssertTrue(malformed.isEmpty)
        let bad = AgentStreamDiagnostic(runID: secret, messageID: secret, issue: .frameTooLarge)
        XCTAssertNil(bad.runID)
        XCTAssertNil(bad.messageID)
    }
}

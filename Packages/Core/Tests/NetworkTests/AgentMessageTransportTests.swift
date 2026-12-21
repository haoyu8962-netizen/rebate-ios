import Foundation
@testable import Network
import XCTest

final class AgentMessageTransportTests: XCTestCase {
    func testReceivesOnlyEventStreamBytes() async {
        let harness = makeHarness()
        let packet = "event: meta\nid: 1\ndata: {}\n\n"
        StubURLProtocol.install { _ in
            .json(status: 200, headers: ["Content-Type": "text/event-stream; charset=utf-8"], body: packet)
        }
        let chunk = Box<Data>()
        let result = await harness.client.sendAgentMessage(
            session: "synthetic", body: "{}", expected: harness.client.currentOwnership(credentialsReadable: true),
            isValid: { true }, receive: { bytes in
                chunk.value = (chunk.value ?? Data()) + bytes
                return true
            }
        )
        guard case .success = result else { return XCTFail("expected a stream") }
        XCTAssertEqual(chunk.value, Data(packet.utf8))
        XCTAssertEqual(StubURLProtocol.requests.first?.path, "/v1/agent/sessions/synthetic/messages")
        XCTAssertEqual(StubURLProtocol.requests.first?.method, "POST")
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }

    func testConsentEnvelopeStaysOnNormalErrorPath() async {
        let harness = makeHarness()
        StubURLProtocol.install { _ in fail(10004, data: #"{"consent_type":"ai_third_party"}"#) }
        let received = Box<Bool>()
        let result = await harness.client.sendAgentMessage(
            session: "synthetic", body: "{}", expected: harness.client.currentOwnership(credentialsReadable: true),
            isValid: { true }, receive: { _ in received.value = true; return true }
        )
        guard case let .failure(code, _, data, _, _, _) = result else { return XCTFail("expected a consent error") }
        XCTAssertEqual(code, 10004)
        XCTAssertNotNil(data)
        XCTAssertNil(received.value)
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }

    func testInvalidatedCallCannotStart() async {
        let harness = makeHarness()
        StubURLProtocol.install { _ in ok() }
        let result = await harness.client.sendAgentMessage(
            session: "synthetic", body: "{}", expected: harness.client.currentOwnership(credentialsReadable: true),
            isValid: { false }, receive: { _ in false }
        )
        XCTAssertEqual(result, .localReject(reason: LocalRejectReason.callCancelled))
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testStopCancelsTheActiveTaskWithoutRetry() async {
        let harness = makeHarness()
        StubURLProtocol.install { _ in .hold("agent-stream") }
        let client = harness.client
        let task = Task {
            await client.sendAgentMessage(
                session: "synthetic", body: "{}", expected: client.currentOwnership(credentialsReadable: true),
                isValid: { true }, receive: { _ in true }
            )
        }
        await StubURLProtocol.waitUntilHeld("agent-stream")
        task.cancel()
        let result = await task.value
        // URLProtocol.stopLoading 与取消完成的回调在不同队列上。
        for _ in 0..<100 where !StubURLProtocol.wasStopped("agent-stream") {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(result.isSuccess)
        XCTAssertTrue(StubURLProtocol.wasStopped("agent-stream"))
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }
}

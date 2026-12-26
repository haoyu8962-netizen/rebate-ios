import Foundation
@testable import Network
import XCTest

private actor ConsentRecorder {
    private var requests: [RequestOwnership] = []
    func accept(_ owner: RequestOwnership) -> Bool {
        requests.append(owner)
        return true
    }

    func all() -> [RequestOwnership] {
        requests
    }
}

final class PrivacyReplayTests: XCTestCase {
    private static let privacy = #"{"consent_type":"privacy"}"#

    private func start(_ first: StubURLProtocol.Reply, then next: StubURLProtocol.Reply = ok()) {
        var count = 0
        StubURLProtocol.install { _ in
            count += 1
            return count == 1 ? first : next
        }
    }

    func testReadAndWriteAfterPrivacyConsentKeepOwnerBodyAndKey() async throws {
        for call in [
            ApiCall(operationId: "getMe"),
            ApiCall(operationId: "createOrderClaim", body: #"{"order_no":"123"}"#),
        ] {
            let recorder = ConsentRecorder()
            let harness = makeHarness(privacyConsent: { await recorder.accept($0) })
            let owner = harness.client.currentOwnership(credentialsReadable: true)
            start(fail(10004, data: Self.privacy))
            let result = await harness.client.send(call)
            guard case .success = result else { return XCTFail("unexpected \(result)") }
            let owners = await recorder.all()
            XCTAssertEqual(owners, [owner])
            let calls = StubURLProtocol.requests
            XCTAssertEqual(calls.count, 2)
            XCTAssertEqual(calls.first?.header("Authorization"), "Bearer access-1")
            XCTAssertEqual(calls.last?.header("Authorization"), calls.first?.header("Authorization"))
            if let body = call.body {
                let key = try XCTUnwrap(calls.first?.header("Idempotency-Key"))
                XCTAssertEqual(calls.last?.header("Idempotency-Key"), key)
                XCTAssertEqual(calls.first?.body, body)
                XCTAssertEqual(calls.last?.body, body)
            }
        }
    }

    func testDeclineReturnsOriginalFailure() async {
        let harness = makeHarness(privacyConsent: { _ in false })
        start(fail(10004, status: 403, data: Self.privacy))
        let result = await harness.client.send(ApiCall(operationId: "getMe"))
        guard case let .failure(code, _, _, _, effect, _) = result else { return XCTFail("unexpected \(result)") }
        XCTAssertEqual(code, 10004)
        XCTAssertEqual(effect.consentType, "privacy")
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }

    func testSecondChallengeDoesNotLoop() async {
        let recorder = ConsentRecorder()
        let harness = makeHarness(privacyConsent: { await recorder.accept($0) })
        StubURLProtocol.install { _ in fail(10004, data: Self.privacy) }
        let result = await harness.client.send(ApiCall(operationId: "getMe"))
        guard case .failure(10004, _, _, _, _, _) = result else { return XCTFail("unexpected \(result)") }
        let owners = await recorder.all()
        XCTAssertEqual(owners.count, 1)
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
    }

    func testSensitiveSubmissionIsNeverRepeated() async {
        let recorder = ConsentRecorder()
        let harness = makeHarness(privacyConsent: { await recorder.accept($0) })
        start(fail(10004, data: Self.privacy))
        let result = await harness.client.send(ApiCall(
            operationId: "createWithdrawal", body: #"{"amount_fen":1000,"payout_account_id":"pa-1"}"#
        ))
        guard case let .failure(10004, _, _, _, effect, _) = result else { return XCTFail("unexpected \(result)") }
        let owners = await recorder.all()
        XCTAssertEqual(owners.count, 1)
        XCTAssertEqual(effect.kind, .guideOnly)
        XCTAssertEqual(effect.replay, .none)
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }

    func testOtherConsentsAndPublicOperationsDoNotTriggerPrivacy() async {
        let recorder = ConsentRecorder()
        let harness = makeHarness(privacyConsent: { await recorder.accept($0) })
        for (id, kind) in [("getMe", "ai_third_party"), ("getMe", "id_verification"), ("getMe", "labor_agreement"),
                           ("getConfig", "privacy"), ("recordConsent", "privacy"), ("getMe", "unknown")] {
            start(fail(10004, data: #"{"consent_type":"\#(kind)"}"#))
            _ = await harness.client.send(ApiCall(operationId: id, body: id == "recordConsent" ? "{}" : nil))
            XCTAssertEqual(StubURLProtocol.requests.count, 1, id)
        }
        let owners = await recorder.all()
        XCTAssertTrue(owners.isEmpty)
    }

    func testInvalidatedSessionDuringConsentCannotSendAgain() async {
        let barrier = ConsentPause()
        let harness = makeHarness(privacyConsent: { _ in await barrier.wait(); return true })
        start(fail(10004, data: Self.privacy))
        let task = Task { await harness.client.send(ApiCall(operationId: "getMe")) }
        for _ in 0..<200 {
            if await barrier.paused {
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        let paused = await barrier.paused
        XCTAssertTrue(paused)
        harness.client.invalidateSessions()
        await barrier.finish()
        _ = await task.value
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }
}

private actor ConsentPause {
    private(set) var paused = false
    private var ended = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        paused = true
        if !ended {
            await withCheckedContinuation { continuation = $0 }
        }
    }

    func finish() {
        ended = true
        continuation?.resume()
        continuation = nil
    }
}

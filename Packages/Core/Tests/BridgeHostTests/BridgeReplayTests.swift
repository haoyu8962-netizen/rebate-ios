@testable import BridgeHost
import Foundation
import XCTest

@MainActor
final class BridgeReplayTests: XCTestCase {
    private let ui = RecordingUI()
    private let service = RecordingServices()
    private var disabled: Set<String> = []
    private var status = BridgeUpdateState.supported
    private var privacy = BridgePrivacy.consented
    private var user: String? = "test#1"
    private static let origin = "https://h5.example.test"
    private static let method = "net.signedRequest"
    private lazy var host = BridgeHost(
        protocol: {
            BridgeProtocol(
                trustedOrigins: [Self.origin, "https://other.example.test"], linkPatterns: [:], shareDomains: []
            )
        },
        caller: { [unowned self] in BridgeCallerState(privacy: privacy, accountKey: user, update: status) },
        services: service,
        ui: ui,
        awaitUpdate: { [unowned self] in status },
        disabledMethods: { [unowned self] in disabled }
    )

    private func params(_ body: Any) -> [String: Any] {
        ["method": "POST", "path": "/v1/orders/claims", "body": body]
    }

    private func send(
        _ body: Any, id: String = "once", gesture: Bool = true, main: Bool = true, origin: String? = nil
    ) async throws -> [String: Any] {
        let envelope: [String: Any] = ["method": Self.method, "params": params(body), "id": id, "v": 1]
        let bytes = try JSONSerialization.data(withJSONObject: envelope)
        let request = try XCTUnwrap(String(bytes: bytes, encoding: .utf8))
        let reply = await withCheckedContinuation { continuation in
            host.handle(raw: request, origin: origin ?? Self.origin, isMainFrame: main, userGesture: gesture) {
                continuation.resume(returning: $0)
            }
        }
        let text = try XCTUnwrap(reply)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func reason(_ response: [String: Any]) -> String? {
        (response["data"] as? [String: Any])?["reason"] as? String
    }

    func testIdenticalObjectsReuseResponseWithoutReorderingArraysOrOverwritingOriginal() async throws {
        let first = try await send(["z": [1, 2], "a": [3]])
        let same = try await send(["a": [3], "z": [1, 2]])
        XCTAssertEqual(first as NSDictionary, same as NSDictionary)
        XCTAssertEqual(same["code"] as? Int, 0)
        let conflict = try await send(["z": [2, 1], "a": [3]])
        XCTAssertEqual(conflict["code"] as? Int, 90002)
        XCTAssertEqual(reason(conflict), "request_id_conflict")
        let differentOrigin = try await send(["z": [1, 2], "a": [3]], origin: "https://other.example.test")
        XCTAssertEqual(differentOrigin["code"] as? Int, 90002)
        let last = try await send(["a": [3], "z": [1, 2]])
        XCTAssertEqual(first as NSDictionary, last as NSDictionary)
        XCTAssertEqual(service.calls, ["signed"])
    }

    func testReplayNeverSkipsGestureOriginAccountOrUpdateChecks() async throws {
        _ = try await send(1)
        let tap = try await send(1, gesture: false)
        let sub = try await send(1, main: false)
        let untrusted = try await send(1, origin: "https://unauthorized.example.test")
        XCTAssertEqual(tap["code"] as? Int, 90404)
        XCTAssertEqual(sub["code"] as? Int, 90403)
        XCTAssertEqual(untrusted["code"] as? Int, 90403)
        disabled = [Self.method]
        let denied = try await send(1)
        XCTAssertEqual(reason(denied), "method_disabled")
        disabled = []
        status = BridgeUpdateState.unknown
        let unknown = try await send(1)
        XCTAssertEqual(unknown["code"] as? Int, 90500)
        status = BridgeUpdateState.supported
        user = nil
        let signedOut = try await send(1)
        XCTAssertEqual(signedOut["code"] as? Int, 90401)
        XCTAssertEqual(service.calls.count, 1)
        user = "test#2"
        _ = try await send(1)
        XCTAssertEqual(service.calls.count, 2)
        host.invalidate()
        _ = try await send(1)
        XCTAssertEqual(service.calls, ["signed", "signed", "closePreview", "signed"])
    }

    func testPayloadLimitIsInUtf8BytesAndChecksTheCompleteParameterObject() async throws {
        let size = try JSONSerialization.data(withJSONObject: params(""), options: [.withoutEscapingSlashes]).count
        let allowed = String(repeating: "a", count: 64 * 1024 - size)
        let exact = try await send(allowed, id: "exact")
        XCTAssertEqual(exact["code"] as? Int, 0)
        let overflow = try await send(allowed + "b")
        XCTAssertEqual(overflow["code"] as? Int, 90002)
        XCTAssertEqual(reason(overflow), "payload_too_large")
        let unicode = try await send(String(repeating: "测", count: 23000))
        XCTAssertEqual(reason(unicode), "payload_too_large")
        XCTAssertEqual(service.calls, ["signed"])
        XCTAssertEqual(service.rejected.map(\.1), [90002, 90002])
    }

    func testInFlightDuplicateAndTimedOutRequestNeverRepeatNativeWork() async throws {
        let held = Gate()
        service.signatureGate = held
        defer { held.open() }
        let deadline = ManualDeadlines()
        host.deadlineTimer = deadline.timer
        let first = Task { @MainActor in try await self.send(["ok": true])["code"] as? Int }
        await waitFor("处理器已启动") { self.service.calls.count == 1 && !deadline.armed.isEmpty }
        let inFlight = try await send(["ok": true])
        XCTAssertEqual(inFlight["code"] as? Int, 90002)
        deadline.fireAll()
        let timeout = try await first.value
        XCTAssertEqual(timeout, 90003)
        host.deadlineTimer = ManualDeadlines().timer
        let replay = try await send(["ok": true])
        XCTAssertEqual(replay["code"] as? Int, 90003)
        XCTAssertEqual(service.calls, ["signed"])
    }
}

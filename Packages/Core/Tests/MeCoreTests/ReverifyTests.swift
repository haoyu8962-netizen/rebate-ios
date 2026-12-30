import CouliNetwork
import Foundation
@testable import MeCore
import WalletCore
import XCTest

private actor CheckIdentityAPI: MeApi {
    var answers: [ApiResult] = []
    var calls: [ApiCall] = []
    var owners: [RequestOwnership?] = []

    func enqueue(_ result: ApiResult) {
        answers.append(result)
    }

    func send(_ call: ApiCall, isValid: @escaping @Sendable () -> Bool,
              sendAllowed: @escaping @Sendable () -> Bool, expected: RequestOwnership?) async -> ApiResult {
        guard isValid(), sendAllowed() else { return .localReject(reason: "inactive") }
        calls.append(call)
        owners.append(expected)
        return answers.isEmpty ? .localReject(reason: "offline") : answers.removeFirst()
    }
}

@MainActor
private final class IdentityAuthorization: ReverifyAuthorization {
    var providers: Set<Reverification.Provider> = [.wechat, .apple]
    var received: [String] = []
    var cancelled = 0
    var answer: Reverification.Authorization = .cancelled
    var suspend = false
    var pending: CheckedContinuation<Reverification.Authorization, Never>?

    func available(_ provider: Reverification.Provider) -> Bool {
        providers.contains(provider)
    }

    func authorize(_ provider: Reverification.Provider, nonce: String) async -> Reverification.Authorization {
        received.append(provider.rawValue + "." + nonce)
        if suspend {
            return await withCheckedContinuation { pending = $0 }
        }
        return answer
    }

    func cancel() {
        cancelled += 1
    }
}

@MainActor
final class ReverifyTests: XCTestCase {
    private let api = CheckIdentityAPI()
    private let auth = IdentityAuthorization()
    private let gate = RetryAfterGate()
    private let owner = RequestOwnership(account: "active", generation: 12, epoch: 23)
    private var current = true
    private var passed = 0
    private var contacts = 0
    private lazy var controller = ReverifyController(
        api: api,
        context: .init(owner: owner, current: { [unowned self] in current }, passed: { [unowned self] in passed += 1 },
                       contact: { [unowned self] in contacts += 1 }),
        gate: gate, authorization: auth
    )

    private func response(_ fields: [String: Any], code: Int = 0) async throws {
        let bytes = try JSONSerialization.data(withJSONObject: fields)
        if code == 0 {
            await api.enqueue(.success(data: bytes, traceId: nil, idempotencyKey: nil))
        } else {
            var effect = ErrorEffect(code: code, kind: .disableButton)
            if code == 42901 {
                effect.disableMillis = 9000
            }
            await api.enqueue(.failure(
                code: code,
                msg: "",
                data: bytes,
                traceId: nil,
                effect: effect,
                idempotencyKey: nil
            ))
        }
    }

    private func start(_ method: String = "id_number", providers: [String] = []) async throws {
        try await response(["required": true, "method": method, "providers": providers,
                            "fail_limit": 4, "fail_remaining": 2])
        controller.load()
        controller.load()
        await wait { !self.controller.busy }
    }

    private func attempt() async throws {
        try await response(["attempt_id": "one", "nonce": "fresh"])
    }

    private func wait(_ done: () -> Bool) async {
        for _ in 0..<300 {
            if done() {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("核实状态未更新")
    }

    private func fields(_ call: ApiCall) throws -> [String: String] {
        try JSONDecoder().decode([String: String].self, from: Data(XCTUnwrap(call.body).utf8))
    }

    private func calls(_ names: [String]) async -> [ApiCall] {
        let calls = await api.calls
        let owners = await api.owners
        XCTAssertEqual(owners, Array(repeating: owner, count: calls.count))
        XCTAssertEqual(calls.map(\.operationId), names)
        XCTAssertTrue(calls.allSatisfy { $0.stepUpToken == nil && $0.summary.isEmpty && $0.requiresSession })
        return calls
    }

    func testManualAndUnsupportedProviderNeverStartAuthorizationOrSubmit() async throws {
        try await start("oauth", providers: ["huawei", "unrecognized"])
        XCTAssertEqual(controller.step, .manual)
        controller.authorize(.wechat)
        controller.verify("value")
        controller.contact()
        XCTAssertEqual(contacts, 1)
        XCTAssertTrue(auth.received.isEmpty)
        _ = await calls(["getReverify"])
    }

    func testAlreadyVerifiedReturnsWithoutComparison() async throws {
        try await response(["required": false, "providers": [], "method": NSNull()])
        controller.load()
        await wait { self.passed == 1 }
        XCTAssertEqual(controller.step, .passed)
        controller.verify("value")
        _ = await calls(["getReverify"])
    }

    func testMalformedAndUntrustedResultsNeverPass() async throws {
        try await response(["required": 0, "providers": []])
        controller.load()
        await wait { self.controller.step == .failed }
        try await start()
        try await response(["passed": 1])
        controller.verify("value")
        await wait { self.controller.step == .failed }
        XCTAssertEqual(passed, 0)
    }

    func testIDComparisonIsExplicitSingleFlightAndNeverReplaysBusiness() async throws {
        try await start()
        XCTAssertEqual(controller.step, .identity(limit: 4))
        controller.verify(" ")
        controller.verify(String(repeating: "z", count: 33))
        XCTAssertEqual(controller.message?.key, "error.20001")
        try await response(["passed": true])
        controller.verify(" example ")
        controller.verify("dupe")
        await wait { self.passed == 1 }
        let sent = await calls(["getReverify", "reverifyByIdNumber"])
        let request = try XCTUnwrap(sent.last)
        XCTAssertEqual(try fields(request), ["id_no": "example"])
        XCTAssertNotNil(request.idempotencyKey)
        XCTAssertNil(controller.message)
    }

    func testRemainingFromServerAndManualOnLastAttempt() async throws {
        try await start()
        try await response(["fail_limit": 4, "fail_remaining": 1], code: 20005)
        controller.verify("first")
        await wait { !self.controller.busy }
        XCTAssertEqual(controller.message?.strings, ["fail_remaining": "1"])
        try await response(["fail_limit": 4, "fail_remaining": 0], code: 20005)
        controller.verify("second")
        await wait { self.controller.step == .manual }
        XCTAssertEqual(controller.message?.strings, ["fail_limit": "4"])
        controller.verify("not-sent")
        let sent = await calls(["getReverify", "reverifyByIdNumber", "reverifyByIdNumber"])
        XCTAssertEqual(Set(sent.compactMap(\.idempotencyKey)).count, 2)
        XCTAssertEqual(passed, 0)
    }

    func testUncertainComparisonOffersOnlyStatusRefresh() async throws {
        try await start()
        controller.verify("first")
        await wait { self.controller.step == .failed }
        controller.verify("again")
        try await response(["required": false, "providers": []])
        controller.load()
        await wait { self.passed == 1 }
        _ = await calls(["getReverify", "reverifyByIdNumber", "getReverify"])
    }

    func testServerChangesMethodWithoutAutomaticReplay() async throws {
        try await start()
        try await response(["method": "oauth"], code: 10010)
        try await response(["required": true, "method": "oauth", "providers": ["apple", "apple", "huawei"],
                            "fail_limit": 4, "fail_remaining": 1])
        controller.verify("first")
        await wait { self.controller.step == .authorize([.apple]) }
        XCTAssertTrue(auth.received.isEmpty)
        _ = await calls(["getReverify", "reverifyByIdNumber", "getReverify"])
    }

    func testProviderAttemptAndVerificationFieldSeparation() async throws {
        try await start("oauth", providers: ["wechat", "apple"])
        auth.answer = .apple(token: "example", code: "example-return")
        try await attempt()
        try await response(["passed": true])
        controller.authorize(.apple)
        controller.authorize(.wechat)
        await wait { self.passed == 1 }
        XCTAssertEqual(auth.received, ["apple.fresh"])
        let sent = await calls(["getReverify", "createOauthAttempt", "reverifyByOauth"])
        guard sent.count == 3 else { return }
        XCTAssertEqual(try fields(sent[1]), ["purpose": "reverify", "provider": "apple"])
        XCTAssertFalse(sent[1].sendsWhenIdentityUnknown)
        XCTAssertEqual(try fields(sent[2]), ["provider": "apple", "attempt_id": "one", "identity_token": "example",
                                             "authorization_code": "example-return"])
    }

    func testWrongProviderResponseCancelledAndExpiredCredentials() async throws {
        try await start("oauth", providers: ["wechat"])
        controller.authorize(.apple)
        for answer in [Reverification.Authorization.cancelled, .apple(token: "a", code: "b"), .wechat(code: "c")] {
            auth.answer = answer
            try await attempt()
            if case .wechat = answer {
                try await response([:], code: 20004)
            }
            controller.authorize(.wechat)
            await wait { !self.controller.busy }
        }
        XCTAssertEqual(passed, 0)
        XCTAssertEqual(controller.message?.key, "error.20004")
        let sent = await calls(["getReverify", "createOauthAttempt", "createOauthAttempt",
                                "createOauthAttempt", "reverifyByOauth"])
        XCTAssertEqual(try fields(XCTUnwrap(sent.last)), ["provider": "wechat", "attempt_id": "one", "code": "c"])
    }

    func testAccountChangeDuringAuthorizationDiscardsCredential() async throws {
        try await start("oauth", providers: ["wechat"])
        auth.suspend = true
        try await attempt()
        controller.authorize(.wechat)
        await wait { self.auth.pending != nil }
        current = false
        auth.pending?.resume(returning: .wechat(code: "late"))
        await wait { !self.controller.busy }
        _ = await calls(["getReverify", "createOauthAttempt"])
        XCTAssertEqual(passed, 0)
    }

    func testTimeoutCancelsAndDiscardsLateAuthorization() async throws {
        try await start("oauth", providers: ["wechat"])
        auth.suspend = true
        controller.timeoutMillis = 100
        try await attempt()
        controller.authorize(.wechat)
        await wait { self.auth.pending != nil && self.auth.cancelled == 1 }
        auth.pending?.resume(returning: .wechat(code: "late"))
        await Task.yield()
        XCTAssertFalse(controller.busy)
        XCTAssertEqual(controller.message?.key, "error.20004")
        _ = await calls(["getReverify", "createOauthAttempt"])
    }
}

extension ReverifyTests {
    func testRegisteredProviderCallbackWaitsUntilForeground() async throws {
        try await parkProviderCallback()
        try await response(["passed": true])
        controller.setForeground(true)
        await wait { self.passed == 1 }
        _ = await calls(["getReverify", "createOauthAttempt", "reverifyByOauth"])
    }

    func testLeavingWithParkedCallbackDoesNotUseCredential() async throws {
        try await parkProviderCallback()
        controller.leave()
        controller.setForeground(true)
        await Task.yield()
        XCTAssertNil(controller.activation)
        XCTAssertEqual(passed, 0)
        _ = await calls(["getReverify", "createOauthAttempt"])
    }

    private func parkProviderCallback() async throws {
        try await start("oauth", providers: ["wechat"])
        auth.suspend = true
        try await attempt()
        controller.authorize(.wechat)
        await wait { self.auth.pending != nil }
        controller.setForeground(false)
        auth.pending?.resume(returning: .wechat(code: "late"))
        await wait { self.controller.activation != nil }
        _ = await calls(["getReverify", "createOauthAttempt"])
    }

    func testRestrictedManualFlowSendsNothing() async {
        let context = ReverifyController.Context(
            owner: owner, current: { true }, passed: { XCTFail("人工不能直接通过") },
            contact: { self.contacts += 1 }
        )
        let manual = ReverifyController(api: api, context: context, gate: gate, authorization: nil, manualOnly: true)
        manual.load()
        manual.verify("ignored")
        manual.authorize(.apple)
        manual.contact()
        XCTAssertEqual(manual.step, .manual)
        XCTAssertEqual(contacts, 1)
        _ = await calls([])
    }

    func testRateLimitAndLeavingPreventFurtherSubmissions() async throws {
        try await start()
        try await response([:], code: 42901)
        controller.verify("value")
        await wait { self.gate.active }
        controller.verify("gated")
        controller.leave()
        gate.reset()
        controller.load()
        _ = await calls(["getReverify", "reverifyByIdNumber"])
    }
}

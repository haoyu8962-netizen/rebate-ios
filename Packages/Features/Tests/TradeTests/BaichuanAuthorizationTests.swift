import Foundation
import TradeJump
import XCTest

@MainActor
final class BaichuanAuthorizationTests: XCTestCase {
    private final class Service: BaichuanAuthorizationService {
        var starts: [@MainActor (Bool) -> Void] = []
        var authorizations: [@MainActor (BaichuanAuthResult) -> Void] = []
        var keys: [String] = []
        var callbacks = 0

        func start(_ reply: @escaping @MainActor (Bool) -> Void) {
            starts.append(reply)
        }

        func authorize(appKey: String, reply: @escaping @MainActor (BaichuanAuthResult) -> Void) {
            keys.append(appKey)
            authorizations.append(reply)
        }

        func handleCallback(_: URL) -> Bool {
            callbacks += 1
            return false
        }
    }

    private let service = Service()
    private var failures = 0

    private func adapter(lifetime: Duration = .seconds(10)) throws -> BaichuanAuthorization {
        try XCTUnwrap(BaichuanAuthorization(service: service, callbackScheme: "tbopen100", lifetime: lifetime))
    }

    private func ready(lifetime: Duration = .seconds(10)) throws -> BaichuanAuthorization {
        let value = try adapter(lifetime: lifetime)
        value.consented { self.failures += 1 }
        value.networkChanged(available: true)
        try XCTUnwrap(service.starts.last)(true)
        XCTAssertTrue(value.supportsSdkToken)
        return value
    }

    func testNoStartUntilConsentAndConnectivityAndWithdrawMakesCompletionObsolete() async throws {
        let value = try adapter()
        value.networkChanged(available: true)
        XCTAssertFalse(value.initialize())
        XCTAssertFalse(value.retryInitIfFailed())
        let rejected = await value.authorize(appKey: "fixture")
        XCTAssertEqual(rejected, .failed)
        XCTAssertTrue(service.starts.isEmpty)
        XCTAssertTrue(service.keys.isEmpty)
        value.consented { self.failures += 1 }
        value.networkChanged(available: false)
        XCTAssertEqual(value.phase, .waitingForNetwork)
        XCTAssertTrue(service.starts.isEmpty)
        value.networkChanged(available: true)
        value.networkChanged(available: true)
        XCTAssertFalse(value.initialize())
        XCTAssertFalse(value.retryInitIfFailed())
        XCTAssertEqual(value.phase, .initializing)
        XCTAssertEqual(service.starts.count, 1)
        value.withdraw()
        try XCTUnwrap(service.starts.first)(true)
        XCTAssertFalse(value.ready)
        XCTAssertEqual(value.phase, .disabled)
        XCTAssertEqual(failures, 0)
    }

    func testFailedStartupReportsExactlyOnceAndOnlyOneRetryRunsAtATime() throws {
        let value = try adapter()
        value.consented { self.failures += 1 }
        value.networkChanged(available: true)
        let first = try XCTUnwrap(service.starts.first)
        first(false)
        first(false)
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(value.phase, .failed)
        XCTAssertFalse(value.retryInitIfFailed())
        XCTAssertFalse(value.retryInitIfFailed())
        XCTAssertEqual(service.starts.count, 2)
        first(true)
        XCTAssertFalse(value.ready)
        try XCTUnwrap(service.starts.last)(true)
        XCTAssertTrue(value.supportsSdkToken)
        value.networkChanged(available: false)
        XCTAssertFalse(value.supportsSdkToken)
        XCTAssertEqual(value.open("unverified"), .initFailed)
        value.networkChanged(available: true)
        XCTAssertEqual(value.open("unverified"), .failed)
        XCTAssertEqual(failures, 1)
    }

    func testCallbackOnlyConsumedByActiveMatchingSessionAndNeverParsedAsACredential() async throws {
        let value = try ready()
        let callback = try XCTUnwrap(URL(string: "tbopen100://reply?access_token=untrusted"))
        XCTAssertTrue(value.handle(callback))
        XCTAssertEqual(service.callbacks, 0)
        let first = Task { await value.authorize(appKey: "public-key") }
        await eventually { self.service.keys.count == 1 }
        XCTAssertFalse(value.supportsSdkToken)
        let other = await value.authorize(appKey: "second")
        XCTAssertEqual(other, .failed)
        XCTAssertFalse(value.handle(try XCTUnwrap(URL(string: "tbopen1000://reply"))))
        XCTAssertFalse(value.handle(try XCTUnwrap(URL(string: "couli://Home"))))
        XCTAssertTrue(value.handle(try XCTUnwrap(URL(string: "tbopen100://fake@example.invalid/"))))
        XCTAssertEqual(service.callbacks, 0)
        XCTAssertTrue(value.handle(callback))
        XCTAssertEqual(service.callbacks, 1)
        XCTAssertEqual(service.keys, ["public-key"])
        let answer = BaichuanAuthResult.token(accessToken: "from-sdk", expiresIn: 180)
        let reply = try XCTUnwrap(service.authorizations.first)
        reply(answer)
        reply(.failed)
        let result = await first.value
        XCTAssertEqual(result, answer)
        XCTAssertTrue(value.handle(callback))
        XCTAssertEqual(service.callbacks, 1)
    }

    func testCancellationAndNewRequestAreIsolatedFromLateSDKCallbacks() async throws {
        let value = try ready()
        let first = Task { await value.authorize(appKey: "first") }
        await eventually { self.service.authorizations.count == 1 }
        let old = try XCTUnwrap(service.authorizations.first)
        first.cancel()
        let cancelled = await first.value
        XCTAssertEqual(cancelled, .cancelled)
        let second = Task { await value.authorize(appKey: "second") }
        await eventually { self.service.authorizations.count == 2 }
        old(.token(accessToken: "stale", expiresIn: 123))
        XCTAssertFalse(value.supportsSdkToken)
        value.withdraw()
        let result = await second.value
        XCTAssertEqual(result, .cancelled)
        try XCTUnwrap(service.authorizations.last)(.token(accessToken: "after-withdrawal", expiresIn: 123))
        XCTAssertEqual(value.phase, .disabled)
        XCTAssertFalse(value.supportsSdkToken)
    }

    func testTimeoutReleasesWaitAndAllowsRetry() async throws {
        let value = try ready(lifetime: .milliseconds(15))
        let result = await value.authorize(appKey: "first")
        XCTAssertEqual(result, .failed)
        XCTAssertTrue(value.supportsSdkToken)
        try XCTUnwrap(service.authorizations.first)(.token(accessToken: "late", expiresIn: 1))
        XCTAssertTrue(value.supportsSdkToken)
    }

    func testNoImplicitAppOrInvalidScheme() async throws {
        for raw in ["tbopen", "tbopen123://", "tbopen-1", "tbopen12X", "couli", "https"] {
            XCTAssertNil(BaichuanAuthorization(service: service, callbackScheme: raw))
        }
        let value = try ready()
        for key in ["", " ", "contains space", "key\nextra"] {
            let result = await value.authorize(appKey: key)
            XCTAssertEqual(result, .failed)
        }
        XCTAssertTrue(service.keys.isEmpty)
    }
}

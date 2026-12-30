import AuthenticationServices
@testable import Login
import XCTest

/// 以本地回调代替 performRequests。系统取消的完成通知也可能晚于下一次授权的开始。
@MainActor
final class AppleCallbackOwnershipTests: XCTestCase {
    private var starts: [ASAuthorizationController] = []

    private func subject(enabled: Bool = true) -> AppleSignInAuthorizer {
        AppleSignInAuthorizer(enabled: enabled) { [weak self] in self?.starts.append($0) }
    }

    private func launch(
        _ authorizer: AppleSignInAuthorizer,
        _ nonce: String
    ) async throws -> (Task<OAuthAuthorization, Never>, ASAuthorizationController) {
        let index = starts.count
        let result = Task { @MainActor in await authorizer.authorize(nonce: nonce) }
        for _ in 0..<200 where starts.count == index {
            try await Task.sleep(for: .milliseconds(1))
        }
        let sender = try XCTUnwrap(starts.dropFirst(index).first)
        let request = try XCTUnwrap(sender.authorizationRequests.singleApple)
        XCTAssertEqual(request.nonce, nonce)
        XCTAssertTrue(request.requestedScopes?.isEmpty ?? true)
        XCTAssertTrue(sender.delegate === authorizer)
        return (result, sender)
    }

    private func send(
        _ result: ASAuthorizationError.Code,
        from sender: ASAuthorizationController,
        to authorizer: AppleSignInAuthorizer
    ) {
        let error = ASAuthorizationError(result)
        authorizer.authorizationController(controller: sender, didCompleteWithError: error)
    }

    func testLateSystemCancellationCannotFinishSecondRequest() async throws {
        let authorizer = subject()
        defer { authorizer.abort() }
        let (first, previous) = try await launch(authorizer, "first")
        let (second, current) = try await launch(authorizer, "second")
        XCTAssertFalse(previous === current)
        let earlier = await first.value
        XCTAssertEqual(earlier, .cancelled)
        send(.canceled, from: previous, to: authorizer)
        send(.failed, from: current, to: authorizer)
        let actual = await second.value
        XCTAssertEqual(actual, .failed)
    }

    func testPreviousFailureAfterAbortCannotFinishCurrentRequest() async throws {
        let authorizer = subject()
        defer { authorizer.abort() }
        let (first, previous) = try await launch(authorizer, "first")
        authorizer.abort()
        authorizer.abort()
        let earlier = await first.value
        XCTAssertEqual(earlier, .cancelled)
        let (second, current) = try await launch(authorizer, "second")
        send(.failed, from: previous, to: authorizer)
        send(.canceled, from: current, to: authorizer)
        let actual = await second.value
        XCTAssertEqual(actual, .cancelled)
    }

    func testDuplicateFailureFromCompletedRequestCannotCancelNextLogin() async throws {
        let authorizer = subject()
        defer { authorizer.abort() }
        let (first, previous) = try await launch(authorizer, "first")
        send(.failed, from: previous, to: authorizer)
        let earlier = await first.value
        XCTAssertEqual(earlier, .failed)
        let (second, current) = try await launch(authorizer, "second")
        send(.failed, from: previous, to: authorizer)
        send(.canceled, from: current, to: authorizer)
        send(.failed, from: current, to: authorizer)
        let actual = await second.value
        XCTAssertEqual(actual, .cancelled)
    }

    func testReplacedAndDuplicateNotificationsDoNotReadTheirResults() async throws {
        let authorizer = subject()
        defer { authorizer.abort() }
        let (first, previous) = try await launch(authorizer, "first")
        let (second, current) = try await launch(authorizer, "second")
        _ = await first.value
        var reads = 0
        func read() -> OAuthAuthorization {
            reads += 1
            return .failed
        }
        authorizer.complete(previous, result: read())
        XCTAssertEqual(reads, 0)
        authorizer.complete(current, result: read())
        authorizer.complete(current, result: read())
        let actual = await second.value
        XCTAssertEqual(actual, .failed)
        XCTAssertEqual(reads, 1)
    }

    func testUnavailableDoesNotStart() async {
        let authorizer = subject(enabled: false)
        let result = await authorizer.authorize(nonce: "unused")
        XCTAssertEqual(result, .unavailable)
        XCTAssertTrue(starts.isEmpty)
    }
}

private extension [ASAuthorizationRequest] {
    var singleApple: ASAuthorizationAppleIDRequest? {
        count == 1 ? first as? ASAuthorizationAppleIDRequest : nil
    }
}

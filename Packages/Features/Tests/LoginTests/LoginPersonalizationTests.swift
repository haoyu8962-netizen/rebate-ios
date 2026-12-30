import Foundation
@testable import Login
import XCTest

@MainActor
final class LoginPersonalizationTests: XCTestCase {
    func testAppleSendsSwitchOnFinalLoginOnlyAndAppliesResultToSavedGeneration() async throws {
        let response = String(loginData(scope: "full", isNew: true).dropLast()) + #","personalization_off":true}"#
        LoginStubProtocol.install { request in
            switch request.path {
            case Paths.attempts: okReply(attemptData)
            case Paths.apple: okReply(response)
            default: okReply()
            }
        }
        let harness = OAuthHarness()
        var received: [(Bool, UInt64)] = []
        harness.service.personalization = {
            LoginPersonalization(off: false, switchedAt: 1_700_000_000_123) { received.append(($0, $1)) }
        }
        let task = Task { @MainActor in
            await harness.oauth.start(provider: OAuthProvider.apple, consentAtMillis: 1_700_000_000_000)
        }
        await harness.waitAuthorizing(harness.apple)
        let attempt = bodyObject(try XCTUnwrap(LoginStubProtocol.requests(path: Paths.attempts).first).body)
        XCTAssertNil(attempt["personalization"])
        harness.apple.complete(.credential(.apple(identityToken: "id-token-1", authorizationCode: "auth-code-1")))
        _ = await task.value
        let body = bodyObject(try XCTUnwrap(LoginStubProtocol.requests(path: Paths.apple).first).body)
        let preference = try XCTUnwrap(body["personalization"] as? [String: Any])
        XCTAssertEqual(preference["off"] as? Bool, false)
        XCTAssertEqual(preference["switched_at"] as? String, "2023-11-14T22:13:20.123Z")
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received.first?.0, true)
        XCTAssertEqual(received.first?.1, harness.service.lastCommit?.generation)
    }

    func testUnusableTimeAndSessionCannotBeTakenForAnExplicitChange() {
        var saved = 0
        for time: Int64? in [nil, -1, 0, Int64.max] {
            var body: [String: Any] = [:]
            let setting = LoginPersonalization(off: true, switchedAt: time) { _, _ in saved += 1 }
            setting.add(to: &body)
            XCTAssertNil(body["personalization"])
            setting.accept(["tokens": ["session_scope": "deletion_only"], "personalization_off": false], saved: 2)
            setting.accept(["tokens": ["session_scope": "full"], "personalization_off": false], saved: nil)
        }
        XCTAssertEqual(saved, 0)
    }
}
